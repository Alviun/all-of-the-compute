--[[
   V-1309 the lamp rebuild, phase 1, client side (patches/v1309_lampparts.lua is the server side). The server publishes
   the lamps whose effect it swapped for the variant without the particle tracks AOC draws (a datastore read through
   aoc:v1309_get_store); this module draws those tracks for every listed lamp: one mesh per particle file (split into
   parts of at most MAX_VERTS vertices), drawn by that file's baked shader (aoc/data/lamps, tools/gen_lamp_particles.py).
   A particle slot is a cube of eight vertices: position = the emitter's world place, normal = the cube corner's sign
   times 1.001 + 0.998 * (q + 1) / 2 for the emitter's rotation quaternion q (w >= 0), colour bytes = emitter seed, slot
   number, emitter phase. The emitter's place is the lamp's world location plus (track offset - mob model origin) turned
   by the lamp's facing (cell lampfacing 2026-12-08: 48 engine emitters of three lamps in four facings exact; until
   then the origin was added unturned, right only at facing 180: Laze's lamp posts). A mob that aligns x to the grid
   (flag 1: the building portals) keeps the form measured on 446 portals (lampspike). One mesh per particle file and CELL x CELL area of the
   world; when the published set or a listed lamp's place changes (checked every CHECK_MS, never more than once a
   second) only the areas whose emitters changed are rebuilt (2026-11-25: rebuilding every lamp's mesh on each new
   generation cost frames of up to 260 ms at night in Cyber's town, nightcam cells). A new generation with the same
   lamps, effects and places rebuilds nothing, and an empty set (the server's radiant:save restore) keeps the meshes for
   EMPTY_HOLD_MS so the same set coming back after the save rebuilds nothing either.
   V-1310 (phase 2): for the listed lamps whose lights the server took out, this client lights them itself. On AOC's HQ
   pipeline (lib/pipeline_cert) as light volumes drawn by the light stages (aoc_lamp_vol.shader, the game's shadowless
   omni light): every RANK_MS the lights whose sphere reaches the screen are ranked by outer radius over depth (the
   engine keeps the lights that cover most of the view) and the first renderer.max_lights are shown, as many as the
   game's own light limit. On another pipeline the lamp's lights alone run as a client-only effect, so that client sees
   the engine's own light.
   2026-11-26: every light has its own volume node, built once and then only shown or hidden. Until 0.98.1 the ranked
   lights were one mesh, torn down and built again whenever the ranked set changed; a moving camera changes it about
   every second, and each rebuild was a long frame (night camera: 26 frames over 60 ms in 3 minutes against 1 without
   the option, cells_fix_20261125_230900 / _231529). Lamps do not move, so a node never needs rebuilding: a new light's
   node is built within BUILD_BUDGET_US per tick, the ranked ones first, then the others in the background.
   2026-11-26: a check (every CHECK_MS and every published set) first scans the lamps' ids, effects, light modes and
   places (V.scan); every emitter is worked out again (V.collect) only when that changed. Before, each check did the
   whole emitter pass, also with nothing changed: a 60-96 ms frame in nearly every 15 s window with the option on
   (night camera nightcam_20261126_l50 / _l250).
   2026-11-28: every particle file has its own baked shader, and the engine unloads a material with its last node. An
   area was rebuilt by destroying its mesh and building the new one, so each rebuild of a file drawn in one area alone
   loaded and compiled that shader again: 30-65 ms inside the rebuild and a long frame after it, every second while the
   lamps go on at dusk and off at dawn (cell lampdawn, cells_fix_20261128_092234: 9 game-loop gaps over 60 ms at dawn,
   3 at dusk; the same rebuild with the material loaded takes 4 us a vertex). Now a hidden node per particle file
   (the keeper) holds the file's material from its first use for as long as the option is on, the new mesh is built
   before the old one is destroyed, a material's first load ends its tick, and the published set's own frame builds
   no area (the ticks do). mods.aoc.v1309_keep_materials=false: the rebuild as before.
   2026-11-28: lamps that join an area are drawn as one more small mesh of those lamps alone; the area is built again as
   one mesh only when it has been still for CONSOLIDATE_MS, a lamp left it, or a place changed. At dusk the lamps light
   one by one over about ten seconds and every area was built again at each published set (409 area builds in one dusk,
   each a new mesh of every lamp in it): the garbage of those builds and the builds themselves were the long frames
   (cell lampdawn 2026-11-28). A particle's seed and phase come from its emitter's place, so an area built again looks
   the same. mods.aoc.v1309_area_deltas=false: every change builds the area again, as before.
   2026-11-28 (second pass, cell lampdawn cells_fix_20261128_101645): the long area ticks left were whole-area builds
   (a lamp gone at dawn, or the consolidation) of 1 900-5 100 vertices, 50-65 ms each when Lua's collector ran inside
   them. A whole-area build is now made CHUNK_VERTS vertices per tick into hidden nodes, which replace the old ones
   in one step when the last chunk is done; and every build reuses one vertex, one normal, one place and one colour
   (their fields are written, the engine copies them into the mesh) instead of making two engine objects per vertex,
   when a check at the first build shows those fields can be written (else the old way).
   2026-11-28 (third pass, cells_fix_20261128_103144): the long frames left were small builds of 72-640 vertices taking
   28-42 ms because Lua's collector ran inside them, paying for this module's own garbage. Less of it: the scan updates
   its record per lamp in place (566 new tables a scan before, at every published set and every CHECK_MS all night); an
   area that lost or moved a lamp is built again once it has been still for REBUILD_STILL_MS, at the latest
   REBUILD_MAX_MS after its first change (at dawn every area was built again at nearly every set); consolidation waits
   until no area has changed for CONSOLIDATE_MS and builds one area per CONSOLIDATE_GAP_MS.
   V-1450 (2026-11-28, Codex G-1382): the ranking of the lights is reused while the light list, the camera's place and
   direction, the view and the light limit are exactly what they were at the last ranking (a still camera ranked the
   same list once a second); showing, hiding and the budgeted node builds still run every tick. One collection builds
   each distinct emitter rotation once (the same facing and track angles gave the same quaternion for every lamp).
   2026-12-25 (Alviun: lamps in a house blink when he zooms in and out fast): the lights were chosen once a second only.
   A camera that flew into a light kept that light's outside node, which draws nothing from within (its back faces are
   culled), so the lamp was dark until the next second; on the way out the lights that came into the picture waited as
   long. Now V.follow looks every frame while the camera moves: a light is given its inside node before the camera
   reaches it (that node is right from any place), the lights are ranked every MOVE_MS (at once after a jump, as
   behind a long frame), those just outside the picture take the places left under the limit, and a lit light keeps its place against one that is hardly larger. A still
   camera costs one comparison. mods.aoc.v1310_follow=false: once a second, as before.
   2026-12-31 (a player's pictures: a wall lamp gone with its wall in x-ray, its lit paper left hanging in the air):
   the game leaves a lamp out together with what carries it, and the engine's own particles and light go with the lamp.
   What this module draws hangs on no lamp, so it stayed. Now every emitter carries what its lamp hangs on
   (V._deps.wall) in the free fourth colour byte, the view is one uniform (V.look) and the shader leaves the particle
   out by the game's own rule (building_vision_service.lua): x-ray by the side of the wall the camera is on, low walls,
   and houses in build mode. V.left_out is the same rule for the lights. The slice and the underground view answer per
   object, so those lamps leave the collection and their areas are built again. mods.aoc.v1309_view=false: as before.
]]
local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1309c'))
V.CHECK_MS = 5000
V.MIN_REBUILD_MS = 1000
V.MAX_VERTS = 60000
V.CELL = 64              -- blocks per side of a mesh area
V.EMPTY_HOLD_MS = 3000
local _installed = false
local _data = nil        -- the server's published set
local _cells = {}        -- 'file|cx|cz' -> { sig, nodes, emitters }
local _keep = {}         -- particle file -> { node = the hidden node holding the file's material }
V._keep_on = true        -- mods.aoc.v1309_keep_materials, read at install
V._deltas_on = true      -- mods.aoc.v1309_area_deltas, read at install
V.CONSOLIDATE_MS = 10000
V.CONSOLIDATE_GAP_MS = 1000
V.REBUILD_STILL_MS = 1000
V.REBUILD_MAX_MS = 3000
local _delta_cells = 0   -- areas drawn as more than one mesh
local _last_change = -1e9      -- realtime of the last queued or dropped area
local _last_consolidate = -1e9
local _built_gen = -1
local _places_key = nil
local _last_build = -1e9
local _empty_since = nil
local _c = { builds = 0, emitters = 0, parts = 0, missing = 0, unmapped = 0, faults = 0, attached = 0,
             lights = 0, volumes = 0, vol_builds = 0, vol_nodes = 0, vol_deferred = 0, vol_shows = 0, vol_hides = 0,
             vol_tick_us_max = 0, fx_started = 0, fx_stopped = 0, cone = 0,
             cells_built = 0, cells_kept = 0, cells_dropped = 0, same_set = 0, empty_held = 0,
             refreshes = 0, refresh_us_max = 0, scans = 0, scan_us_max = 0, collects = 0, collect_us_max = 0,
             rank_us_max = 0, chg_wall = 0, chg_cut = 0, looks = 0, chg_new = 0, chg_gone = 0, chg_effect = 0, chg_presence = 0, chg_moved = 0, scan_unplaced = 0,
             areas_built = 0, area_deferred = 0, pending_us_max = 0, keepers = 0, deltas_built = 0, consolidated = 0,
             follows = 0, turned = 0, follow_us = 0, follow_us_max = 0 }
local _snap, _snap_n = nil, 0   -- the last scan: sid -> { alias, own lights, x, y, z, facing, scan, wall, wall read at
                                --   scan, cut away } (V.scan)
V.WALL_SCANS = 8           -- what a lamp hangs on is read again every so many scans (a house's own lamp gets its mark late)
V._view_on = true          -- mods.aoc.v1309_view, read at install
local _look = { 0, 0, 0, 0 }   -- what the shaders were last told (V.look)
local _cut_now = false     -- the slice or the underground view is on, as of the last scan
V.RANK_MS = 1000
V.MOVE_MS = 100            -- the lights are ranked this often while the camera moves
V.JUMP = 8                  -- blocks in one frame after which the ranking does not wait; V.JUMP_TURN the same for the view
V.JUMP_TURN = 0.25
V.WIDE = 1.25              -- while following: the picture and this share around it
V.KEEP_LIT = 1.15          -- while following: a lit light counts as this much larger
V.NEAR_IN = 48             -- blocks from a light's reach within which its inside node is built ahead
V._follow_on = true        -- mods.aoc.v1310_follow, read at install
V.BUILD_BUDGET_US = 3000   -- realtime per tick for building new volume nodes
-- key -> { l = light, out = node (camera outside: depth tested, back faces culled), inn = node (camera inside: no depth
-- test, front faces culled), shown = nil | 'o' | 'i' }
local _vol = {}
local _vol_list = {}       -- the keys of _lights in their order, for the background build
local _vol_next = 1
local _lights = {}       -- the listed lamps' lights: { x, y, z, r1, r2, red, green, blue }
local _client_fx = {}    -- id -> { re, fx }: lights run as client-only effects (not AOC's pipeline)
V.counters = _c
-- a level-1 icosphere (unit vertices, faces counter-clockwise from outside), scaled by ICO_SCALE to enclose its sphere
local ICO_V = {
   { -0.52573, 0.85065, 0.00000 },
   { 0.52573, 0.85065, 0.00000 },
   { -0.52573, -0.85065, 0.00000 },
   { 0.52573, -0.85065, 0.00000 },
   { 0.00000, -0.52573, 0.85065 },
   { 0.00000, 0.52573, 0.85065 },
   { 0.00000, -0.52573, -0.85065 },
   { 0.00000, 0.52573, -0.85065 },
   { 0.85065, 0.00000, -0.52573 },
   { 0.85065, 0.00000, 0.52573 },
   { -0.85065, 0.00000, -0.52573 },
   { -0.85065, 0.00000, 0.52573 },
   { -0.80902, 0.50000, 0.30902 },
   { -0.50000, 0.30902, 0.80902 },
   { -0.30902, 0.80902, 0.50000 },
   { 0.30902, 0.80902, 0.50000 },
   { 0.00000, 1.00000, 0.00000 },
   { 0.30902, 0.80902, -0.50000 },
   { -0.30902, 0.80902, -0.50000 },
   { -0.50000, 0.30902, -0.80902 },
   { -0.80902, 0.50000, -0.30902 },
   { -1.00000, 0.00000, 0.00000 },
   { 0.50000, 0.30902, 0.80902 },
   { 0.80902, 0.50000, 0.30902 },
   { -0.50000, -0.30902, 0.80902 },
   { 0.00000, 0.00000, 1.00000 },
   { -0.80902, -0.50000, -0.30902 },
   { -0.80902, -0.50000, 0.30902 },
   { 0.00000, 0.00000, -1.00000 },
   { -0.50000, -0.30902, -0.80902 },
   { 0.80902, 0.50000, -0.30902 },
   { 0.50000, 0.30902, -0.80902 },
   { 0.80902, -0.50000, 0.30902 },
   { 0.50000, -0.30902, 0.80902 },
   { 0.30902, -0.80902, 0.50000 },
   { -0.30902, -0.80902, 0.50000 },
   { 0.00000, -1.00000, 0.00000 },
   { -0.30902, -0.80902, -0.50000 },
   { 0.30902, -0.80902, -0.50000 },
   { 0.50000, -0.30902, -0.80902 },
   { 0.80902, -0.50000, -0.30902 },
   { 1.00000, 0.00000, 0.00000 },
}
local ICO_F = { 0, 12, 14, 11, 13, 12, 5, 14, 13, 12, 13, 14, 0, 14, 16, 5, 15, 14, 1, 16, 15, 14, 15, 16, 0, 16, 18, 1, 17, 16, 7, 18, 17, 16, 17, 18, 0, 18, 20, 7, 19, 18, 10, 20, 19, 18, 19, 20, 0, 20, 12, 10, 21, 20, 11, 12, 21, 20, 21, 12, 1, 15, 23, 5, 22, 15, 9, 23, 22, 15, 22, 23, 5, 13, 25, 11, 24, 13, 4, 25, 24, 13, 24, 25, 11, 21, 27, 10, 26, 21, 2, 27, 26, 21, 26, 27, 10, 19, 29, 7, 28, 19, 6, 29, 28, 19, 28, 29, 7, 17, 31, 1, 30, 17, 8, 31, 30, 17, 30, 31, 3, 32, 34, 9, 33, 32, 4, 34, 33, 32, 33, 34, 3, 34, 36, 4, 35, 34, 2, 36, 35, 34, 35, 36, 3, 36, 38, 2, 37, 36, 6, 38, 37, 36, 37, 38, 3, 38, 40, 6, 39, 38, 8, 40, 39, 38, 39, 40, 3, 40, 32, 8, 41, 40, 9, 32, 41, 40, 41, 32, 4, 33, 25, 9, 22, 33, 5, 25, 22, 33, 22, 25, 2, 35, 27, 4, 24, 35, 11, 27, 24, 35, 24, 27, 6, 37, 29, 2, 26, 37, 10, 29, 26, 37, 26, 29, 8, 39, 31, 6, 28, 39, 7, 31, 28, 39, 28, 31, 9, 41, 23, 8, 30, 41, 1, 23, 30, 41, 30, 23 }
local ICO_SCALE = 1.08
local CUBE = { 1, 3, 7, 1, 7, 5, 0, 4, 6, 0, 6, 2, 2, 6, 7, 2, 7, 3, 0, 1, 5, 0, 5, 4, 4, 5, 7, 4, 7, 6, 0, 2, 3, 0, 3, 1 }
-- lib.clock_us looked up once per VM: a require on every frame went through env.lua's module lookup (D4); the clock
-- itself is still read on every call
local _clock = nil
local function _now_us()
   local m = _clock
   if m == nil then
      m = require('lib.clock_us')
      _clock = m
   end
   return m.now_us()
end
V._deps = {
   map = function()
      local M = require 'lib.lamp_particles_map'   -- not a tail call: env.lua resolves the mod from this frame
      return M
   end,
   entity = function(id) return radiant.entities.get_entity(id) end,
   camera = function() return stonehearth.camera:get_position(), stonehearth.camera:get_forward(), stonehearth.camera:get_left() end,
   -- the camera's projection (as V-1112): world point -> screen pixels, and the screen's size
   projection = function()
      local rc = _radiant.renderer.get_camera()
      local scr = _radiant.renderer.screen
      local ok, sw, sh = pcall(function() return scr.get_width(), scr.get_height() end)
      if not ok then sw, sh = scr:get_width(), scr:get_height() end
      return function(x, y, z)
         local s = rc:world_to_screen(_radiant.csg.Point3(x, y, z))
         return s.x, s.y
      end, sw, sh
   end,
   max_lights = function() return tonumber(radiant.util.get_global_config('renderer.max_lights', 50)) or 50 end,
   pipeline_ok = function()
      local PC = require 'lib.pipeline_cert'   -- not a tail call: env.lua resolves the mod from this frame
      local ok = PC.aoc_pipeline()
      return ok == true
   end,
   render_entity = function(e) return _radiant.client.get_render_entity(e) end,
   realtime = function() return radiant.get_realtime() * 1000 end,
   pose = function()
      local c = _radiant.renderer.get_camera()
      return c:get_position(), c:get_forward()
   end,
   frame = function(fn) return _radiant.client.trace_render_frame():on_frame_start('aoc v1310 follow', fn) end,
   -- what the game leaves out: the building view (0 normal, 1 x-ray, 2 low walls), whether houses are left out (build
   -- mode), and the camera's x and z as the game's rule takes them
   view = function()
      local R = stonehearth.renderer
      local mode = R:get_building_vision_mode()
      local p = stonehearth.camera:get_position()
      return mode == 'xray' and 1 or mode == 'rpg' and 2 or 0, R:get_ui_mode() == 'build', math.floor(p.x), math.floor(p.z)
   end,
   tell = function(x, y, z, w) _radiant.renderer.set_global_uniform_vec4('aocLampView', x, y, z, w) end,
   -- the wall or roof a lamp hangs on, as the game's rule sees it (building_vision_service.lua:195-300): 1-4 the outside
   -- is +x -x +z -z, 5 a roof; + 8 left out with low walls; + 16 part of a house
   wall = function(e)
      local function side(n)
         if n.z ~= 0 then return n.z > 0 and 3 or 4 end
         return n.x > 0 and 1 or 2
      end
      local dir, low, house = 0, 0, 0
      local tag = e:get('stonehearth:build2:fixture_renderer_tag')
      local n = tag and tag.get_normal and tag:get_normal()
      if n and n.y == 0 then dir, low = side(n), 8 end
      local mob = e:get_component('mob')
      local p = mob and mob:get_parent()
      for _ = 1, 8 do
         if not p then break end
         local s = p:get('stonehearth:build2:structure')
         if s then
            house = 16
            local vis = s.get_vis_options and s:get_vis_options()
            if vis and vis.normal then
               if dir == 0 then dir = side(vis.normal) end
               if vis.hide_in_rpg then low = 8 end
            elseif vis and vis.vanish_on_level then
               dir, low = 5, 8
            end
            break
         end
         mob = p:get_component('mob')
         p = mob and mob:get_parent()
      end
      return dir + low + house
   end,
   -- the slice and the underground view: what they are set to (false: both off), and whether a lamp is cut away, which
   -- the object standing in the world decides for all it carries (subterranean_view_service.lua:571-582)
   cut = function()
      local S = stonehearth.subterranean_view
      local under = S.xray_mode ~= nil and S.xray_mode ~= '' and S.xray_mode
      if not (S.clip_enabled or under) then return false end
      return tostring(S.clip_enabled and S.clip_height) .. ' ' .. tostring(under)
   end,
   cut_away = function(e)
      local top = e
      for _ = 1, 16 do
         local mob = top:get_component('mob')
         local p = mob and mob:get_parent()
         if not p then return false end
         if p:get_component('terrain') then break end
         top = p
      end
      local h = stonehearth.subterranean_view._entity_visibility_handles[top:get_id()]
      return h ~= nil and h:get_visible() == false
   end,
   listen = function(obj, event, fn) return radiant.events.listen(obj, event, fn) end,
   now_us = _now_us,
   create_node = function(mesh, material)
      local node = _radiant.client.create_mesh_node(RenderRootNode, mesh)
      node:set_can_query(false)
      node:set_material(material)
      return node
   end,
   -- a hidden node that draws nothing (three equal points at a lamp's place) and carries `material`
   keeper = function(material, x, y, z)
      local Vertex, Color4, Point3 = _radiant.csg.Vertex, _radiant.csg.Color4, _radiant.csg.Point3
      local mesh = _radiant.csg.Mesh()
      local p, n, c = Point3(x, y, z), Point3(0, 0, 0), Color4(0, 0, 0, 255)
      local base = mesh:add_vertex(Vertex(p, n, c))
      mesh:add_vertex(Vertex(p, n, c))
      mesh:add_vertex(Vertex(p, n, c))
      mesh:add_index(base); mesh:add_index(base + 1); mesh:add_index(base + 2)
      local node = _radiant.client.create_mesh_node(RenderRootNode, mesh)
      node:set_can_query(false)
      node:set_material(material)
      pcall(function() node:set_visible(false) end)
      return node
   end,
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
   on_loop = function(name, fn) return radiant.on_game_loop(name, fn) end,
   rng = function() return _radiant.math.get_default_rng() end,
}

-- harness only (aoc:rp_v1309_state 'blame', tools/cells/lampdawn.ps1): what this module did inside every game-loop gap
-- of BLAME_MS or more and inside the gap before it (the engine's share of a node made or destroyed can land one loop
-- later). Nothing is listened to or counted until the harness arms it.
V.BLAME_MS = 50
local _blame = nil
local BLAME_FIELDS = { 'refresh_us', 'pending_us', 'rank_us', 'verts', 'made', 'destroyed', 'vol_made', 'vol_destroyed', 'store', 'keeper_us',
                       'build_us', 'destroy_us', 'gc_kb' }
local function _b(field, v)
   local b = _blame
   if b then b.cur[field] = (b.cur[field] or 0) + v end
end

-- quaternion helpers: {x, y, z, w}
local function q_axis(ax, deg)
   local h = math.rad(deg) / 2
   local s = math.sin(h)
   if ax == 'x' then return { s, 0, 0, math.cos(h) } end
   if ax == 'y' then return { 0, s, 0, math.cos(h) } end
   return { 0, 0, s, math.cos(h) }
end
local function q_mul(a, b)
   return { a[4] * b[1] + a[1] * b[4] + a[2] * b[3] - a[3] * b[2],
            a[4] * b[2] - a[1] * b[3] + a[2] * b[4] + a[3] * b[1],
            a[4] * b[3] + a[1] * b[2] - a[2] * b[1] + a[3] * b[4],
            a[4] * b[4] - a[1] * b[1] - a[2] * b[2] - a[3] * b[3] }
end
-- the emitter's rotation: the lamp's facing about y, then the track's rotation (Horde's order y * x * z; every lamp
-- track in the inventory turns about one axis only)
function V.emitter_q(facing, rx, ry, rz)
   local q = q_axis('y', facing or 0)
   q = q_mul(q, q_mul(q_axis('y', ry or 0), q_mul(q_axis('x', rx or 0), q_axis('z', rz or 0))))
   if q[4] < 0 then q = { -q[1], -q[2], -q[3], -q[4] } end
   return q
end

-- the size of the normal that carries one quaternion component (the shader decodes (|n| - 1.001) / 0.998 * 2 - 1)
local function enc(v)
   if v > 1 then v = 1 elseif v < -1 then v = -1 end
   return 1.001 + 0.998 * (v + 1) / 2
end

-- the emitter's world place: location + R(facing) * (track offset - model origin); a mob with x aligned to the grid:
-- location + model origin - half a block along |R x| + R(facing) * track offset (the portals' measured form)
function V.place(loc, mo, facing, align, x, y, z)
   local r = math.rad(facing or 0)
   local c, s = math.cos(r), math.sin(r)
   local mx, my, mz = mo and mo.x or 0, mo and mo.y or 0, mo and mo.z or 0
   if align == 1 then return loc.x + mx - 0.5 * math.abs(c) + x * c + z * s, loc.y + my + y, loc.z + mz - 0.5 * math.abs(s) - x * s + z * c end
   x, z = x - mx, z - mz   -- the model's origin turns with the lamp (no covered lamp has a vertical origin: y is unmeasured)
   return loc.x + x * c + z * s, loc.y - my + y, loc.z - x * s + z * c
end

local function _destroy(nodes)
   for _, n in ipairs(nodes) do pcall(function() n:destroy() end) end
   _b('destroyed', #nodes)
end
local function _destroy_cells()
   for _, cell in pairs(_cells) do _destroy(cell.nodes) end
   _cells = {}
   _delta_cells = 0
end
local function _node_count()
   local n = 0
   for _, cell in pairs(_cells) do n = n + #cell.nodes end
   return n
end
local function _emitter_count()
   local n = 0
   for _, cell in pairs(_cells) do n = n + cell.emitters end
   return n
end
local function _drop_keepers()
   for file, k in pairs(_keep) do
      if k.node then pcall(function() k.node:destroy() end) end
      _keep[file] = nil
   end
end

-- every listed lamp's emitters per particle file: { [file] = { { px, py, pz, q }, ... } }; the same emitters per
-- particle file and area: { ['file|cx|cz'] = { file, list } }; the key holds each lamp's id, effect, light mode and place
function V.collect(data, map)
   local per, missing, unmapped, key, lights, lit_ids, cells = {}, 0, 0, {}, {}, {}, {}
   -- V-1450: one quaternion per distinct (facing, track angles) in this collection; emitters only read it
   local qmemo = {}
   local function rotation(facing, rx, ry, rz)
      local a = qmemo[facing]; if not a then a = {}; qmemo[facing] = a end
      local b = a[rx or 0]; if not b then b = {}; a[rx or 0] = b end
      local c = b[ry or 0]; if not c then c = {}; b[ry or 0] = c end
      local q = c[rz or 0]
      if not q then q = V.emitter_q(facing, rx, ry, rz); c[rz or 0] = q end
      return q
   end
   for sid, rec in pairs(data and data.lamps or {}) do
      local alias = type(rec) == 'table' and rec.a or rec
      local own_lights = type(rec) == 'table' and rec.l == true
      local entry = map.effects[alias]
      local e = entry and V._deps.entity(tonumber(sid))
      if not entry then
         unmapped = unmapped + 1
      elseif not (e and e:is_valid()) then
         missing = missing + 1
      else
         local ok, loc = pcall(radiant.entities.get_world_location, e)
         if ok and loc then
            local facing = radiant.entities.get_facing(e) or 0
            local mo, align = nil, 0
            pcall(function()
               local mob = e:get_component('mob')
               mo = mob:get_model_origin()
               align = mob:get_align_to_grid_flags() or 0
            end)
            local seen = _snap and _snap[sid]
            local wall, gone = seen and seen[8] or 0, seen and seen[10] or false
            key[#key + 1] = string.format('%s:%s:%s:%.2f,%.2f,%.2f,%d:%d%s', sid, tostring(alias), own_lights and 'l' or '-', loc.x, loc.y, loc.z, facing, wall, gone and 'c' or '')
            local area = math.floor(loc.x / V.CELL) .. '|' .. math.floor(loc.z / V.CELL)
            for _, t in ipairs(gone and {} or entry.tracks) do
               local px, py, pz = V.place(loc, mo, facing, align, t[2], t[3], t[4])
               local em = { px, py, pz, rotation(facing, t[5], t[6], t[7]), wall }
               local list = per[t[1]]
               if not list then list = {}; per[t[1]] = list end
               list[#list + 1] = em
               local ck = t[1] .. '|' .. area
               local cell = cells[ck]
               if not cell then cell = { file = t[1], list = {} }; cells[ck] = cell end
               cell.list[#cell.list + 1] = em
            end
            if own_lights then
               lit_ids[#lit_ids + 1] = { tonumber(sid), e, entry }
               for _, li in ipairs(gone and {} or entry.lights or {}) do
                  local lx, ly, lz = V.place(loc, mo, facing, align, li[1], li[2], li[3])
                  lights[#lights + 1] = { lx, ly, lz, li[4], li[5], li[6], li[7], li[8], wall = wall }
               end
            end
         else
            missing = missing + 1
         end
      end
   end
   table.sort(key)
   return per, missing, unmapped, table.concat(key, ';'), lights, lit_ids, cells
end

-- whether the listed lamps, their effects, light modes or places changed since the last scan: one location and facing
-- per lamp, no emitter math and no tables per emitter. V.collect works every emitter out again and cost a long frame
-- at each check (every CHECK_MS and every published set) in a town with many lamps, also when nothing had changed
-- (night camera 2026-11-26: a 60-96 ms frame in nearly every 15 s window with the option on). Places are compared to
-- the hundredth, as V.collect's key prints them.
local function _r2(v) return math.floor(v * 100 + 0.5) end
local _scan_gen = 0
function V.scan(data, map)
   _scan_gen = _scan_gen + 1
   local gen = _scan_gen
   local first = _snap == nil
   if first then _snap = {} end
   local snap, n, same = _snap, 0, not first
   local cut = false
   if V._view_on then
      local ok, c = pcall(V._deps.cut)
      cut = ok and c ~= false and c ~= nil
   end
   _cut_now = cut
   for sid, rec in pairs(data and data.lamps or {}) do
      local alias = type(rec) == 'table' and rec.a or rec
      local own = type(rec) == 'table' and rec.l == true
      local x, y, z, fc
      local e = map.effects[alias] and V._deps.entity(tonumber(sid)) or nil
      if e then
         if e:is_valid() then
            local ok, loc = pcall(radiant.entities.get_world_location, e)
            if ok and loc then
               x, y, z = _r2(loc.x), _r2(loc.y), _r2(loc.z)
               fc = math.floor((radiant.entities.get_facing(e) or 0) + 0.5)
            end
         end
      end
      n = n + 1
      if x == nil then _c.scan_unplaced = _c.scan_unplaced + 1 end
      local s = snap[sid]
      if not s then
         s = {}
         snap[sid] = s
         if not first then same = false; _c.chg_new = _c.chg_new + 1 end
      elseif s[1] ~= alias or s[2] ~= own then
         same = false; _c.chg_effect = _c.chg_effect + 1
      elseif (s[3] == nil) ~= (x == nil) then
         same = false; _c.chg_presence = _c.chg_presence + 1   -- the client lost or found the lamp's entity or place
      elseif s[3] ~= x or s[4] ~= y or s[5] ~= z or s[6] ~= fc then
         same = false; _c.chg_moved = _c.chg_moved + 1
      end
      if V._view_on and x ~= nil then
         -- read when the lamp is new or has moved, the others in turn
         if s[8] == nil or s[3] ~= x or s[4] ~= y or s[5] ~= z or gen - s[9] >= V.WALL_SCANS then
            local late = s[8] == nil and n % V.WALL_SCANS or 0
            local ok, w = pcall(V._deps.wall, e)
            w = ok and w or s[8] or 0
            if s[8] ~= nil and s[8] ~= w then same = false; _c.chg_wall = _c.chg_wall + 1 end
            s[8], s[9] = w, gen - late
         end
         local gone = false
         if cut then
            local ok, g = pcall(V._deps.cut_away, e)
            gone = ok and g == true
         end
         if (s[10] == true) ~= gone then
            s[10] = gone
            if not first then same = false; _c.chg_cut = _c.chg_cut + 1 end
         end
      end
      s[1], s[2], s[3], s[4], s[5], s[6], s[7] = alias, own, x, y, z, fc, gen
   end
   for sid, s in pairs(snap) do
      if s[7] ~= gen then
         snap[sid] = nil
         if not first then same = false; _c.chg_gone = _c.chg_gone + 1 end
      end
   end
   _snap_n = n
   return not same
end
function V._reset_scan() _snap, _snap_n = nil, 0 end
-- harness only: the longest-step counters from now on (the night camera's window)
function V.reset_max()
   for _, k in ipairs({ 'refresh_us_max', 'scan_us_max', 'collect_us_max', 'rank_us_max', 'vol_tick_us_max', 'pending_us_max' }) do _c[k] = 0 end
end

-- harness only (aoc:rp_v1309_state with probe): the cost of one V.collect (what every check paid before 2026-11-26)
-- and of one V.scan on the current set, each run n times; the scan's own record is put back afterwards
function V.probe(n)
   local now = V._deps.now_us
   local map = V._deps.map()
   local out = { lamps = 0, collect_us_max = 0, collect_us_sum = 0, scan_us_max = 0, scan_us_sum = 0, n = n }
   for _ in pairs(_data and _data.lamps or {}) do out.lamps = out.lamps + 1 end
   local keep, keep_n = _snap, _snap_n
   for _ = 1, n do
      local t0 = now()
      V.collect(_data, map)
      local t1 = now()
      V.scan(_data, map)
      local t2 = now()
      out.collect_us_sum, out.scan_us_sum = out.collect_us_sum + (t1 - t0), out.scan_us_sum + (t2 - t1)
      if t1 - t0 > out.collect_us_max then out.collect_us_max = t1 - t0 end
      if t2 - t1 > out.scan_us_max then out.scan_us_max = t2 - t1 end
   end
   _snap, _snap_n = keep, keep_n
   return out
end

-- an emitter as text, to tell the emitters of two builds apart (cell_sig sorts these)
local function _em_key(em)
   local q = em[4]
   return string.format('%.3f,%.3f,%.3f,%.4f,%.4f,%.4f,%d', em[1], em[2], em[3], q[1], q[2], q[3], em[5] or 0)
end

-- an area's emitters as text in a fixed order: equal text, equal mesh (up to the random seed and phase per emitter)
function V.cell_sig(list)
   local s = {}
   for i, em in ipairs(list) do s[i] = _em_key(em) end
   table.sort(s)
   return table.concat(s, ';')
end

-- the emitters of `list` beyond those of `built` (counted per key), or nil when one of `built` is gone from `list`
function V.added(built, list)
   local have = {}
   for _, em in ipairs(built) do local k = _em_key(em); have[k] = (have[k] or 0) + 1 end
   local extra = {}
   for _, em in ipairs(list) do
      local k = _em_key(em)
      if (have[k] or 0) > 0 then have[k] = have[k] - 1 else extra[#extra + 1] = em end
   end
   for _, n in pairs(have) do if n > 0 then return nil end end
   return extra
end

-- the lights the engine would keep: those whose sphere reaches the screen, ranked by their size on screen (outer radius
-- over depth; the engine keeps the lights that cover most of the view), the first `n`. Plain arithmetic on the
-- camera's position and axes: a call into the renderer per light cost 2.3 ms a frame (cell lampprof 2026-11-24).
-- `view` = { left, up, th, tv }: the camera's left and up unit vectors and the screen's half width and half height as
-- tangents (V.view_of, measured once per ranking). A round cone instead let lights below the screen's lower edge take
-- the places of lamps in view (a lit house front dark in the paused picture, cell v1309 2026-11-24), so the cone
-- (VIEW_HALF_TAN) is only the fallback when the projection could not be read.
V.VIEW_HALF_TAN = 0.9
-- the view from two points through the camera's projection: a point 10 blocks ahead and one a block to its left give
-- the focal length in pixels, and the screen's size gives the half width and half height as tangents
function V.view_of(cam, fwd, left, project, sw, sh)
   local d = 10
   local ax, ay = project(cam.x + fwd.x * d, cam.y + fwd.y * d, cam.z + fwd.z * d)
   local bx, by = project(cam.x + fwd.x * d + left.x, cam.y + fwd.y * d + left.y, cam.z + fwd.z * d + left.z)
   local ll = math.sqrt(left.x * left.x + left.y * left.y + left.z * left.z)
   local f = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay)) * d / ll
   if not (f > 1 and sw and sh and sw > 0 and sh > 0) then return nil end
   local L = { x = left.x / ll, y = left.y / ll, z = left.z / ll }
   local ux, uy, uz = fwd.y * L.z - fwd.z * L.y, fwd.z * L.x - fwd.x * L.z, fwd.x * L.y - fwd.y * L.x
   local ul = math.sqrt(ux * ux + uy * uy + uz * uz)
   if ul < 1e-6 then return nil end
   return { left = L, up = { x = ux / ul, y = uy / ul, z = uz / ul }, th = sw / 2 / f, tv = sh / 2 / f }
end
-- whether the game leaves out what hangs on `c` (V._deps.wall) in the view last told to the shaders; the same rule as
-- left_out in the particle shaders (tools/gen_lamp_particles.py)
function V.left_out(c, x, z)
   if c < 1 then return false end
   local house = c >= 16
   local k = house and c - 16 or c
   local low = k >= 8
   local side = low and k - 8 or k
   if house and _look[4] > 0 then return true end
   local mode = _look[1]
   if mode == 0 then return false end
   if mode == 2 then return low end
   if side == 1 then return _look[2] >= x end
   if side == 2 then return _look[2] <= x end
   if side == 3 then return _look[3] >= z end
   if side == 4 then return _look[3] <= z end
   return side == 5
end

function V.rank(lights, cam, fwd, n, view)
   local keep, cx, cy, cz, fx, fy, fz = {}, cam.x, cam.y, cam.z, fwd.x, fwd.y, fwd.z
   local tan = V.VIEW_HALF_TAN
   local lx, ly, lz, ux, uy, uz, th, tv, kh, kv
   if view then
      lx, ly, lz, ux, uy, uz = view.left.x, view.left.y, view.left.z, view.up.x, view.up.y, view.up.z
      th, tv = view.th, view.tv
      kh, kv = math.sqrt(1 + th * th), math.sqrt(1 + tv * tv)   -- a sphere touches a side plane at r / cos
   end
   local wide = V._follow_on and V.WIDE or nil
   local special = _look[1] > 0 or _look[4] > 0
   for i = 1, #lights do
      local l = lights[i]
      local dx, dy, dz = l[1] - cx, l[2] - cy, l[3] - cz
      local along = dx * fx + dy * fy + dz * fz
      local r = l[5]
      local d2 = dx * dx + dy * dy + dz * dz
      if special and V.left_out(l.wall or 0, l[1], l[3]) then
         -- gone with its wall
      elseif d2 <= r * r then
         keep[#keep + 1] = { l, 1e9 }   -- the camera within the light's reach
      elseif along > -r then
         local inside, near
         if view then
            local x = math.abs(dx * lx + dy * ly + dz * lz)
            local y = math.abs(dx * ux + dy * uy + dz * uz)
            inside = x <= th * along + r * kh and y <= tv * along + r * kv
            near = not inside and wide and x <= wide * (th * along + r * kh) and y <= wide * (tv * along + r * kv)
         else
            local side2 = d2 - along * along
            local reach = tan * (along > 0 and along or 0) + r * 1.5
            inside = side2 <= reach * reach
         end
         if inside or near then
            local size = r / (along > r and along or r)
            local rec = wide and l.key and _vol[l.key]
            if rec and rec.shown then size = size * V.KEEP_LIT end
            keep[#keep + 1] = { l, near and size * 1e-4 or size }   -- those in the picture first
         end
      end
   end
   table.sort(keep, function(a, b) return a[2] > b[2] end)
   local out = {}
   for i = 1, math.min(n, #keep) do out[i] = keep[i][1] end
   return out
end

local function _byte(v)
   v = math.floor(v * 255 + 0.5)
   if v < 0 then return 0 elseif v > 255 then return 255 end
   return v
end

local function _vol_mesh(list)
   local Mesh, Vertex, Color4, Point3 = _radiant.csg.Mesh, _radiant.csg.Vertex, _radiant.csg.Color4, _radiant.csg.Point3
   local mesh = Mesh()
   local mut = V.mutable()
   local loc, nrm, col0, vx
   if mut then
      loc, nrm, col0 = Point3(0, 0, 0), Point3(0, 0, 0), Color4(0, 0, 0, 255)
      vx = Vertex(loc, nrm, col0)
   end
   for _, l in ipairs(list) do
      local r = l[5] * ICO_SCALE
      local cr, cg, cb, ca = _byte(l[6] / 4), _byte(l[7] / 4), _byte(l[8] / 4), _byte(l[4] / l[5])
      local p, col
      if mut then
         loc.x, loc.y, loc.z = l[1], l[2], l[3]
         vx.location = loc
         col0.r, col0.g, col0.b, col0.a = cr, cg, cb, ca
         vx.color = col0
      else
         p = Point3(l[1], l[2], l[3])
         col = Color4(cr, cg, cb, ca)
      end
      local base
      for i, v in ipairs(ICO_V) do
         local idx
         if mut then
            nrm.x, nrm.y, nrm.z = v[1] * r, v[2] * r, v[3] * r
            vx.normal = nrm
            idx = mesh:add_vertex(vx)
         else
            idx = mesh:add_vertex(Vertex(p, Point3(v[1] * r, v[2] * r, v[3] * r), col))
         end
         if i == 1 then base = idx end
      end
      for _, ci in ipairs(ICO_F) do mesh:add_index(base + ci) end
   end
   return mesh
end

local VOL_MAT = { o = 'materials/aoc_lamp_vol.material.json', i = 'materials/aoc_lamp_vol_in.material.json' }

local function _vol_key(l)
   local k = l.key   -- a light is never written after V.collect made it
   if not k then
      k = string.format('%.2f,%.2f,%.2f,%.2f,%.2f,%.3f,%.3f,%.3f', l[1], l[2], l[3], l[4], l[5], l[6], l[7], l[8])
      l.key = k
   end
   return k
end

local function _destroy_rec(rec)
   if rec.out then pcall(function() rec.out:destroy() end); rec.out = nil; _b('vol_destroyed', 1) end
   if rec.inn then pcall(function() rec.inn:destroy() end); rec.inn = nil; _b('vol_destroyed', 1) end
   rec.shown = nil
end

local function _drop_volumes()
   for _, rec in pairs(_vol) do _destroy_rec(rec) end
   _vol, _vol_list, _vol_next = {}, {}, 1
end
V._drop_volumes = _drop_volumes

-- the volume pool follows the listed lights: a light that is gone loses its nodes, a light that stays keeps them
function V.sync_volumes(lights)
   local keep, list = {}, {}
   for _, l in ipairs(lights) do
      local k = _vol_key(l)
      if not keep[k] then
         keep[k] = true
         list[#list + 1] = k
         if not _vol[k] then _vol[k] = { l = l } end
      end
   end
   for k, rec in pairs(_vol) do
      if not keep[k] then
         _destroy_rec(rec)
         _vol[k] = nil
      end
   end
   _vol_list, _vol_next = list, 1
end

-- one light's volume node, hidden until shown
local function _build(rec, side)
   local node = V._deps.create_node(_vol_mesh({ rec.l }), VOL_MAT[side])
   pcall(function() node:set_visible(false) end)
   if side == 'i' then rec.inn = node else rec.out = node end
   _c.vol_nodes = _c.vol_nodes + 1
   _b('vol_made', 1)
   return node
end

-- the node of one side ('i' inside, 'o' outside); nil when it is not built (no `and/or`: a missing inside node must not
-- fall through to the outside one)
local function _node(rec, side)
   if side == 'i' then return rec.inn end
   return rec.out
end

local function _show(rec, side)
   local node = _node(rec, side)
   if rec.shown == side then return end
   if rec.shown then
      local old = _node(rec, rec.shown)
      if old then pcall(function() old:set_visible(false) end) end
      _c.vol_hides = _c.vol_hides + 1
   end
   pcall(function() node:set_visible(true) end)
   rec.shown = side
   _c.vol_shows = _c.vol_shows + 1
end

local function _hide(rec)
   if not rec.shown then return end
   local node = _node(rec, rec.shown)
   if node then pcall(function() node:set_visible(false) end) end
   rec.shown = nil
   _c.vol_hides = _c.vol_hides + 1
end

-- the distance from its lamp within which a light is drawn by its inside node; _lead: how far the camera may get before
-- the next look
local _lead = 0
local function _in_reach(l) return l[5] * ICO_SCALE * 1.1 + _lead end

-- the ranked lights shown, every other light hidden; new nodes within the tick's budget (ranked first)
function V.show_volumes(list, cam, t0)
   local now = V._deps.now_us
   local function budget_left()
      local ok, t = pcall(now)
      return not (ok and t0 and t) or (t - t0) < V.BUILD_BUDGET_US
   end
   local want, near = {}, nil
   for _, l in ipairs(list) do
      local k = _vol_key(l)
      local dx, dy, dz = l[1] - cam.x, l[2] - cam.y, l[3] - cam.z
      local away = math.sqrt(dx * dx + dy * dy + dz * dz) - _in_reach(l)
      want[k] = away <= 0 and 'i' or 'o'
      if not _vol[k] then _vol[k] = { l = l } end
      if V._follow_on and away > 0 and away <= V.NEAR_IN and not _vol[k].inn then
         near = near or {}
         near[#near + 1] = _vol[k]
      end
   end
   for k, rec in pairs(_vol) do
      if rec.shown and (not want[k] or (not V._follow_on and rec.shown ~= want[k])) then _hide(rec) end
   end
   local shown = 0
   for _, l in ipairs(list) do
      local k = _vol_key(l)
      local side, rec = want[k], _vol[k]
      local node = _node(rec, side)
      if not node and budget_left() then node = _build(rec, side); _c.vol_builds = _c.vol_builds + 1 end
      if node then
         _show(rec, side)
         shown = shown + 1
      else
         if rec.shown then shown = shown + 1 end   -- its other node stays until this one is built
         _c.vol_deferred = _c.vol_deferred + 1
      end
   end
   -- the other lights' outside nodes in the background, so that a light coming into view is only shown
   while _vol_next <= #_vol_list and budget_left() do
      local rec = _vol[_vol_list[_vol_next]]
      if rec and not rec.out then _build(rec, 'o') end
      _vol_next = _vol_next + 1
   end
   -- then the inside nodes of the lights the camera is not far from
   for i = 1, near and #near or 0 do
      if not budget_left() then break end
      _build(near[i], 'i')
   end
   return shown
end

-- not AOC's pipeline: the listed lamps' lights alone as client-only effects (the engine lights them as before)
-- the realtime clock in microseconds, and the longest time a counted step took since t0
local function _us() local ok, t = pcall(V._deps.now_us); return ok and t or nil end
local function _took(t0, field, blame)
   local t1 = t0 and _us()
   if not t1 then return end
   if t1 - t0 > _c[field] then _c[field] = t1 - t0 end
   if blame then _b(blame, t1 - t0) end
end

function V._blame_loop()
   local b, now = _blame, _us()
   if not (b and now) then return end
   if b.last then
      local gap = (now - b.last) / 1000
      if gap >= V.BLAME_MS and gap < 30000 then
         b.over50 = b.over50 + 1
         if gap > 60 then b.over60 = b.over60 + 1 end
         if gap > 100 then b.over100 = b.over100 + 1 end
         if gap > b.max then b.max = gap end
         if next(b.cur) or next(b.prev) then b.with_work = b.with_work + 1 end
         local t = { string.format('%d', gap) }
         for _, c in ipairs({ b.cur, b.prev }) do
            local f = {}
            for i, name in ipairs(BLAME_FIELDS) do f[i] = string.format('%d', c[name] or 0) end
            t[#t + 1] = table.concat(f, '/')
         end
         b.i = b.i % 30 + 1
         b.rows[b.i] = table.concat(t, '_')
      end
   end
   b.last, b.prev, b.cur = now, b.cur, {}
end

-- arm = true starts (or clears) the record; returns the record so far, nil when it was never armed
function V.blame(arm)
   if arm then
      local listener = _blame and _blame.listener
      _blame = { cur = {}, prev = {}, rows = {}, i = 0, over50 = 0, over60 = 0, over100 = 0, max = 0, with_work = 0 }
      _blame.listener = listener or V._deps.on_loop('aoc v1309 blame', V._blame_loop)
   end
   local b = _blame
   if not b then return nil end
   return { over50 = b.over50, over60 = b.over60, over100 = b.over100, max = math.floor(b.max + 0.5), with_work = b.with_work,
            rows = table.concat(b.rows, ' ') }
end

function V.client_fx(lit_ids)
   local want = {}
   for _, r in ipairs(lit_ids) do want[r[1]] = r end
   for id, h in pairs(_client_fx) do
      if not want[id] then
         pcall(function() h.re:stop_client_only_effect(h.fx) end)
         _client_fx[id] = nil
         _c.fx_stopped = _c.fx_stopped + 1
      end
   end
   for id, r in pairs(want) do
      if not _client_fx[id] and r[3].lightfx then
         local ok, re = pcall(V._deps.render_entity, r[2])
         if ok and re then
            local okf, fx = pcall(function() return re:start_client_only_effect(r[3].lightfx) end)
            if okf and fx then
               _client_fx[id] = { re = re, fx = fx }
               _c.fx_started = _c.fx_started + 1
            end
         end
      end
   end
end

-- V-1450: the last ranking's inputs, compared number for number, and its result
local _rank_in, _rank_new = {}, {}
local _rank_lights, _rank_list = nil, nil
local function _rank_inputs(t, cam, fwd, view, cap)
   t[1], t[2], t[3], t[4], t[5], t[6], t[7] = cam.x, cam.y, cam.z, fwd.x, fwd.y, fwd.z, cap
   if view then
      t[8], t[9], t[10], t[11], t[12], t[13], t[14], t[15] = view.left.x, view.left.y, view.left.z, view.up.x, view.up.y, view.up.z, view.th, view.tv
   else
      for i = 8, 15 do t[i] = false end
   end
   t[16], t[17], t[18], t[19] = _look[1], _look[2], _look[3], _look[4]
end
local function _same_inputs(a, b)
   for i = 1, 19 do if a[i] ~= b[i] then return false end end
   return true
end
function V._forget_rank() _rank_lights, _rank_list = nil, nil end
local _ranked_at = nil      -- realtime of the last ranking

function V.refresh_lights()
   local pipeline = false
   pcall(function() pipeline = V._deps.pipeline_ok() end)
   if not pipeline or #_lights == 0 then
      _drop_volumes()
      V._forget_rank()
      _c.volumes = 0
      return
   end
   local okt, t0 = pcall(V._deps.now_us)
   if not okt then t0 = nil end
   _ranked_at = V._deps.realtime()
   local okc, cam, fwd, left = pcall(V._deps.camera)
   if not (okc and cam and fwd) then return end
   local view = nil
   if left then
      local okp, project, sw, sh = pcall(V._deps.projection)
      if okp and project then
         local okv, v = pcall(V.view_of, cam, fwd, left, project, sw, sh)
         if okv then view = v end
      end
   end
   if not view then _c.cone = _c.cone + 1 end
   local cap = V._deps.max_lights()
   _rank_inputs(_rank_new, cam, fwd, view, cap)
   local list
   if _rank_list and _rank_lights == _lights and _same_inputs(_rank_new, _rank_in) then
      list = _rank_list
      _c.rank_reused = (_c.rank_reused or 0) + 1
   else
      _c.rank_new = (_c.rank_new or 0) + 1
      list = V.rank(_lights, cam, fwd, cap, view)
      _rank_lights, _rank_list = _lights, list
      _rank_in, _rank_new = _rank_new, _rank_in
   end
   _took(t0, 'rank_us_max')
   _c.volumes = V.show_volumes(list, cam, t0)
   local okn, t1 = pcall(V._deps.now_us)
   if okn and t0 and t1 and t1 - t0 > _c.vol_tick_us_max then _c.vol_tick_us_max = t1 - t0 end
   if okn and t0 and t1 then _b('rank_us', t1 - t0) end
end

-- the view as the shaders and the lights are to know it; told only when it changed, the camera's place in x-ray alone
function V.look()
   local mode, build, x, z = V._deps.view()
   if mode ~= 1 then x, z = 0, 0 end
   local w = build and 1 or 0
   local l = _look
   if l[1] == mode and l[2] == x and l[3] == z and l[4] == w then return false end
   local step = l[1] ~= mode or l[4] ~= w
   l[1], l[2], l[3], l[4] = mode, x, z, w
   V._deps.tell(mode, x, z, w)
   _c.looks = _c.looks + 1
   -- with a camera in motion the lights are ranked by V.follow
   if step or not V._follow_on then V.refresh_lights() end
   return true
end

-- the slice or the underground view was turned on, off or moved: the lamps are asked at once, and again while the game
-- (V-1732) still walks through its objects. While one of the two is on they are asked every CUT_MS
V.CUT_MS = 1000
local _cut, _cut_at, _cut_left = false, 0, 0
function V.watch_cut()
   local c = V._deps.cut()
   local now = V._deps.realtime()
   if c ~= _cut then
      _cut, _cut_left = c, 4
   elseif _cut_left > 0 then
      if now - _cut_at < V.CUT_MS / 4 then return end
      _cut_left = _cut_left - 1
   elseif not c or now - _cut_at < V.CUT_MS then
      return
   end
   _cut_at = now
   _last_build = -1e9
   V._cut_step = true
   local ok = pcall(V.refresh)
   V._cut_step = nil
   if not ok then _c.faults = _c.faults + 1 end
end

-- every frame, after the camera's own step. `at` is the place and direction last acted on, so that a slow drift adds up
-- and the camera's endless last thousandths do not count
local _at, _due = nil, false
function V.follow()
   if #_lights == 0 or not _rank_list or not V._follow_on then _at, _lead = nil, 0; return end
   local p, f = V._deps.pose()
   local a = _at
   local step, turn = 0, 0
   if a then
      local dx, dy, dz = p.x - a[1], p.y - a[2], p.z - a[3]
      step = math.sqrt(dx * dx + dy * dy + dz * dz)
      turn = math.abs(f.x - a[4]) + math.abs(f.y - a[5]) + math.abs(f.z - a[6])
      if step < 0.05 and turn < 0.002 then
         _lead = 0
         if _due and V._deps.realtime() - (_ranked_at or 0) >= V.MOVE_MS then   -- the camera has stopped: once more
            _due = false
            V.refresh_lights()
         end
         return
      end
   else
      a = {}
      _at = a
   end
   a[1], a[2], a[3], a[4], a[5], a[6] = p.x, p.y, p.z, f.x, f.y, f.z
   _c.follows = _c.follows + 1
   local t0 = _us()
   _lead = 1 + 2 * step
   for _, l in ipairs(_rank_list) do
      local rec = _vol[_vol_key(l)]
      if rec and rec.shown == 'o' then
         local dx, dy, dz = l[1] - p.x, l[2] - p.y, l[3] - p.z
         local reach = _in_reach(l)
         if dx * dx + dy * dy + dz * dz <= reach * reach then
            local t = _us()
            if rec.inn or not t0 or not t or t - t0 < V.BUILD_BUDGET_US then
               if not rec.inn then _build(rec, 'i'); _c.vol_builds = _c.vol_builds + 1 end
               _show(rec, 'i')
               _c.turned = _c.turned + 1
            end
         end
      end
   end
   _due = true
   if step >= V.JUMP or turn >= V.JUMP_TURN or V._deps.realtime() - (_ranked_at or 0) >= V.MOVE_MS then
      _due = false
      V.refresh_lights()
   end
   _took(t0, 'follow_us_max')
   local t1 = _us()
   if t0 and t1 then _c.follow_us = _c.follow_us + (t1 - t0) end
end
-- tests and the cell lampzoom: the pool, and the lights ranked last
function V._vol_for_tests() return _vol, _rank_list end
function V._lights_for_tests(lights) _lights = lights end

V._last_per = {}
-- an emitter's particle seed and phase (0..255 each) from its place: the same emitter looks the same in every build
function V.seed_of(x, y, z)
   local a = math.sin(x * 12.9898 + y * 78.233 + z * 37.719) * 43758.5453
   local b = math.sin(x * 39.3468 + y * 11.135 + z * 83.155) * 24634.6345
   return math.floor((a - math.floor(a)) * 256) % 256, math.floor((b - math.floor(b)) * 256) % 256
end

-- whether the engine's Point3, Color4 and Vertex fields can be written and read back (checked once): a build then
-- reuses one of each instead of making two engine objects per vertex
function V.mutable()
   if V._mut ~= nil then return V._mut end
   local ok, res = pcall(function()
      local P, C, Vx = _radiant.csg.Point3, _radiant.csg.Color4, _radiant.csg.Vertex
      local p = P(0, 0, 0)
      p.x, p.y, p.z = 1.5, 2.5, 3.5
      local c = C(1, 2, 3, 4)
      c.r, c.g, c.b, c.a = 9, 8, 7, 6
      local v = Vx(P(0, 0, 0), P(0, 0, 0), C(0, 0, 0, 255))
      v.location = p
      v.normal = P(4, 5, 6)
      v.color = c
      local l, n, cc = v.location, v.normal, v.color
      return p.x == 1.5 and p.y == 2.5 and p.z == 3.5 and l.x == 1.5 and l.y == 2.5 and l.z == 3.5
         and n.x == 4 and n.y == 5 and n.z == 6 and cc.r == 9 and cc.g == 8 and cc.b == 7 and cc.a == 6
   end)
   V._mut = ok and res == true
   return V._mut
end

-- a mesh builder for one particle file: emitters are appended (V.append) and V.finish returns the nodes, at most
-- MAX_VERTS vertices each; `hidden` nodes are made invisible and shown by V.finish (a build spread over several ticks)
function V.builder(f, hidden)
   local b = { f = f, nodes = {}, mesh = nil, verts = 0, hidden = hidden, mut = V.mutable() }
   if b.mut then
      local P, C = _radiant.csg.Point3, _radiant.csg.Color4
      b.loc, b.nrm, b.col = P(0, 0, 0), P(0, 0, 0), C(0, 0, 0, 255)
      b.v = _radiant.csg.Vertex(b.loc, b.nrm, b.col)
   end
   return b
end

local function _flush(b)
   if b.mesh and b.verts > 0 then
      local t0 = _blame and _us()
      local node = _radiant.client.create_mesh_node(RenderRootNode, b.mesh)
      node:set_can_query(false)
      node:set_material(b.f.material)
      if b.hidden then pcall(function() node:set_visible(false) end) end
      b.nodes[#b.nodes + 1] = node
      if t0 then V._create_us = (V._create_us or 0) + ((_us() or t0) - t0) end
      _b('verts', b.verts)
      _b('made', 1)
   end
   b.mesh, b.verts = nil, 0
end

-- emitters list[i..j] into the builder
function V.append(b, list, i, j)
   local f = b.f
   local Mesh, Vertex, Color4, Point3 = _radiant.csg.Mesh, _radiant.csg.Vertex, _radiant.csg.Color4, _radiant.csg.Point3
   for n = i, math.min(j, #list) do
      local em = list[n]
      if not b.mesh or b.verts + f.k * 8 > V.MAX_VERTS then
         _flush(b)
         b.mesh = Mesh()
      end
      local mesh = b.mesh
      local q = em[4]
      local nx, ny, nz = enc(q[1]), enc(q[2]), enc(q[3])
      local seed, phase = V.seed_of(em[1], em[2], em[3])
      local held = 255 - (em[5] or 0)   -- what the lamp hangs on; 255 nothing
      local p
      if b.mut then
         b.loc.x, b.loc.y, b.loc.z = em[1], em[2], em[3]
         b.v.location = b.loc
      else
         p = Point3(em[1], em[2], em[3])
      end
      for slot = 0, f.k - 1 do
         local col
         if b.mut then
            b.col.r, b.col.g, b.col.b, b.col.a = seed, slot, phase, held
            b.v.color = b.col
         else
            col = Color4(seed, slot, phase, held)
         end
         local base
         for corner = 0, 7 do
            local sx = (corner % 2 == 1) and nx or -nx
            local sy = (math.floor(corner / 2) % 2 == 1) and ny or -ny
            local sz = (math.floor(corner / 4) % 2 == 1) and nz or -nz
            local idx
            if b.mut then
               b.nrm.x, b.nrm.y, b.nrm.z = sx, sy, sz
               b.v.normal = b.nrm
               idx = mesh:add_vertex(b.v)
            else
               idx = mesh:add_vertex(Vertex(p, Point3(sx, sy, sz), col))
            end
            if corner == 0 then base = idx end
         end
         for _, ci in ipairs(CUBE) do mesh:add_index(base + ci) end
         b.verts = b.verts + 8
      end
   end
end

-- the last mesh made into a node; hidden nodes shown
function V.finish(b)
   _flush(b)
   if b.hidden then
      for _, node in ipairs(b.nodes) do pcall(function() node:set_visible(true) end) end
   end
   return b.nodes
end

-- one particle file's emitters (one area) as mesh nodes of at most MAX_VERTS vertices each
function V.build_list(f, list, rng)
   local b = V.builder(f, false)
   V.append(b, list, 1, #list)
   return V.finish(b)
end

-- areas waiting for their rebuild: 'file|cx|cz' -> { sig, file, list }; built within AREA_BUDGET_US per tick, the old
-- meshes staying until then. At dusk and dawn hundreds of lamps change within a minute: rebuilding every changed area
-- in one go cost frames of 800-1 260 ms (night camera 2026-11-26, Faster lamps alone, the longest refresh 124 ms).
V.AREA_BUDGET_US = 4000
V.PENDING_MS = 100
local _pending = {}

-- the file's keeper, made at the file's first area: true when its material was loaded now
local function _keeper(file, f, em)
   if _keep[file] or not em then return false end
   local t0 = _us()
   local ok, node = pcall(V._deps.keeper, f.material, em[1], em[2], em[3])
   _keep[file] = { node = ok and node or nil }
   if ok and node then _c.keepers = _c.keepers + 1 else _c.faults = _c.faults + 1 end
   if t0 then _b('keeper_us', (_us() or t0) - t0) end
   return true
end

local function _set_cell(ck, cell)
   local old = _cells[ck]
   if old and (old.deltas or 0) > 0 then _delta_cells = _delta_cells - 1 end
   if cell and (cell.deltas or 0) > 0 then _delta_cells = _delta_cells + 1 end
   _cells[ck] = cell
end

-- an unfinished build's hidden nodes (a job replaced or dropped before its last chunk)
local function _drop_job(p)
   if p and p.b then _destroy(p.b.nodes); p.b = nil end
end
V._drop_job = _drop_job
V.CHUNK_VERTS = 800

function V.work_pending()
   local t0 = _us()
   local map = V._deps.map()
   local keep = V._keep_on
   local chunks = V._deltas_on and keep
   local n = 0
   local g0 = _blame and collectgarbage('count')
   local now_ms = V._deps.realtime()
   for ck, p in pairs(_pending) do
      if n > 0 and t0 then
         local t = _us()
         if t and t - t0 >= V.AREA_BUDGET_US then _c.area_deferred = _c.area_deferred + 1; break end
      end
      if p.due and p.due > now_ms then
         -- an area that lost or moved a lamp waits until it is still (REBUILD_STILL_MS, at most REBUILD_MAX_MS)
      else
      n = n + 1
      local have = _cells[ck]
      local f = map.files[p.file]
      if not f then
         _pending[ck] = nil
         _drop_job(p)
      else
         local loaded = keep and _keeper(p.file, f, p.list[1])
         local tb = _blame and _us()
         -- lamps joined the area: one more mesh of those alone (while the area is still the one they joined)
         local delta = p.extra ~= nil and have ~= nil and have.sig == p.base
         if p.extra and not delta and not p.b then p.extra = nil end
         local items = delta and p.extra or p.list
         if not chunks then
            -- every build at once, the old mesh first (the build before 2026-11-28)
            _pending[ck] = nil
            if delta then
               local nodes = V.build_list(f, items)
               for _, node in ipairs(nodes) do have.nodes[#have.nodes + 1] = node end
               _set_cell(ck, { sig = p.sig, nodes = have.nodes, emitters = #p.list, list = p.list, file = p.file,
                               deltas = (have.deltas or 0) + 1, changed = V._deps.realtime() })
               _c.deltas_built = _c.deltas_built + 1
            else
               if have and not keep then _destroy(have.nodes) end
               local nodes = V.build_list(f, items)
               if have and keep then _destroy(have.nodes) end
               _set_cell(ck, { sig = p.sig, nodes = nodes, emitters = #p.list, list = p.list, file = p.file, deltas = 0,
                               changed = V._deps.realtime() })
               _c.areas_built = _c.areas_built + 1
            end
            if tb then _b('build_us', (_us() or tb) - tb) end
         else
            -- CHUNK_VERTS vertices a tick into hidden nodes; they replace the old ones when the last chunk is done
            if not p.b then p.b = V.builder(f, true); p.i = 1 end
            local per = math.max(1, math.floor(V.CHUNK_VERTS / (f.k * 8)))
            V.append(p.b, items, p.i, p.i + per - 1)
            p.i = p.i + per
            if tb then _b('build_us', (_us() or tb) - tb) end
            if p.i > #items then
               _pending[ck] = nil
               local nodes = V.finish(p.b)
               p.b = nil
               if delta then
                  for _, node in ipairs(nodes) do have.nodes[#have.nodes + 1] = node end
                  _set_cell(ck, { sig = p.sig, nodes = have.nodes, emitters = #p.list, list = p.list, file = p.file,
                                  deltas = (have.deltas or 0) + 1, changed = V._deps.realtime() })
                  _c.deltas_built = _c.deltas_built + 1
               else
                  local td = _blame and _us()
                  if have then _destroy(have.nodes) end
                  if td then _b('destroy_us', (_us() or td) - td) end
                  _set_cell(ck, { sig = p.sig, nodes = nodes, emitters = #p.list, list = p.list, file = p.file, deltas = 0,
                                  changed = V._deps.realtime() })
                  _c.areas_built = _c.areas_built + 1
                  if p.consolidate then _c.consolidated = _c.consolidated + 1 end
               end
            end
         end
         if loaded then break end   -- a material and shader load is a tick's worth
      end
      end
   end
   -- nothing built: when no area has changed for CONSOLIDATE_MS, one area drawn as several meshes is built again as
   -- one, at most one per CONSOLIDATE_GAP_MS
   if n == 0 and _delta_cells > 0 and now_ms - _last_change >= V.CONSOLIDATE_MS and now_ms - _last_consolidate >= V.CONSOLIDATE_GAP_MS then
      for ck, cell in pairs(_cells) do
         if (cell.deltas or 0) > 0 and not _pending[ck] then
            _pending[ck] = { sig = cell.sig, file = cell.file, list = cell.list, consolidate = true }
            _last_consolidate = now_ms
            break
         end
      end
   end
   if g0 then _b('gc_kb', math.floor(collectgarbage('count') - g0)) end
   return n
end

-- the areas whose emitters changed are queued for a rebuild (the first ones built at once), the others kept; areas no
-- longer listed are dropped at once
function V.build_cells(cells, _map, force)
   local seen, queued, kept, dropped = {}, 0, 0, 0
   for ck, cell in pairs(cells) do
      seen[ck] = true
      local sig = V.cell_sig(cell.list)
      local have = _cells[ck]
      if have and have.sig == sig and not force then
         kept = kept + 1
         _pending[ck] = nil
      else
         -- only lamps added (dusk): those alone, as one more mesh of the area
         local extra = (V._deltas_on and not force and have and have.list) and V.added(have.list, cell.list) or nil
         if extra and #extra == 0 then extra = nil end
         local old = _pending[ck]
         if not (old and old.sig == sig and not force) then
            _drop_job(old)
            local p = { sig = sig, file = cell.file, list = cell.list, extra = extra, base = extra and have.sig or nil }
            if have and not extra and not force and V._deltas_on and not V._cut_step then
               -- a lamp gone or moved: built when the area has been still, at the latest REBUILD_MAX_MS after its first change
               local now = V._deps.realtime()
               p.first = (old and old.first) or now
               p.due = math.min(now + V.REBUILD_STILL_MS, p.first + V.REBUILD_MAX_MS)
            end
            _pending[ck] = p
         end
         queued = queued + 1
      end
   end
   for ck, have in pairs(_cells) do
      if not seen[ck] then
         _destroy(have.nodes)
         _set_cell(ck, nil)
         dropped = dropped + 1
      end
   end
   for ck, p in pairs(_pending) do
      if not seen[ck] then _drop_job(p); _pending[ck] = nil end
   end
   if queued > 0 or dropped > 0 then _last_change = V._deps.realtime() end
   -- the published set's own frame already scanned and collected every lamp: the ticks build (the control leg builds
   -- the first areas here, as before 2026-11-28)
   if not V._keep_on then V.work_pending() end
   return _emitter_count(), _node_count(), queued, kept, dropped
end

function V.refresh(force)
   local t0 = _us()
   V._refresh(force)
   _c.refreshes = _c.refreshes + 1
   _took(t0, 'refresh_us_max', 'refresh_us')
end

-- harness only: n particle cubes built into mesh nodes in front of the camera as V.build_list builds an area, the Lua
-- mesh building and the node creation timed apart; the nodes of the call before are destroyed first (n = 0: only that)
local _bench_nodes = nil
function V.bench(n)
   local out = { destroyed = 0 }
   if _bench_nodes then
      local t0 = _us()
      out.destroyed = #_bench_nodes
      _destroy(_bench_nodes)
      _bench_nodes = nil
      out.destroy_us = (_us() or 0) - (t0 or 0)
   end
   n = tonumber(n) or 0
   if n <= 0 then return out end
   local map = V._deps.map()
   local names = {}
   for name in pairs(map.files) do names[#names + 1] = name end
   table.sort(names)
   local f = map.files[names[1]]
   local cam, fwd = V._deps.camera()
   local list = {}
   for i = 1, math.ceil(n / f.k) do
      list[i] = { cam.x + fwd.x * 60 + (i % 40) * 0.5, cam.y + fwd.y * 60, cam.z + fwd.z * 60 + math.floor(i / 40) * 0.5, { 0, 0, 0, 1 } }
   end
   V._create_us = 0
   local t0 = _us()
   _bench_nodes = V.build_list(f, list, V._deps.rng())
   local total = (_us() or 0) - (t0 or 0)
   out.file, out.k, out.emitters, out.verts, out.nodes = names[1], f.k, #list, #list * f.k * 8, #_bench_nodes
   out.create_us, out.assemble_us = V._create_us, total - V._create_us
   return out
end

function V._refresh(force)
   local now = V._deps.realtime()
   if now - _last_build < V.MIN_REBUILD_MS then return end
   local data = _data
   if not (data and data.on) then
      if next(_cells) then _destroy_cells(); _built_gen = -1; _places_key = nil end
      _drop_keepers()
      for ck, p in pairs(_pending) do _drop_job(p); _pending[ck] = nil end
      V._reset_scan()
      _empty_since = nil
      _lights = {}
      _c.lights = 0
      V.client_fx({})
      V.refresh_lights()
      return
   end
   -- the server's radiant:save restore publishes an empty set and the same set again at its next poll: keep the meshes
   if not force and next(_cells) and next(data.lamps or {}) == nil then
      if _empty_since == nil then _empty_since = now end
      if now - _empty_since < V.EMPTY_HOLD_MS then _c.empty_held = _c.empty_held + 1; return end
   else
      _empty_since = nil
   end
   local map = V._deps.map()
   local ts = _us()
   local changed = V.scan(data, map)
   _c.scans = _c.scans + 1
   _took(ts, 'scan_us_max')
   if not force and not changed and _places_key ~= nil then
      if data.gen ~= _built_gen then _built_gen = data.gen; _c.same_set = _c.same_set + 1 end
      return
   end
   local tc = _us()
   local per, missing, unmapped, key, lights, lit_ids, cells = V.collect(data, map)
   _c.collects = _c.collects + 1
   _took(tc, 'collect_us_max')
   if not force and key == _places_key then
      if data.gen ~= _built_gen then _built_gen = data.gen; _c.same_set = _c.same_set + 1 end
      return
   end
   _last_build = now
   V._last_per = per
   local emitters, parts, built, kept, dropped = V.build_cells(cells, map, force)
   _built_gen, _places_key = data.gen, key
   _c.builds = _c.builds + 1
   _c.cells_built, _c.cells_kept, _c.cells_dropped = _c.cells_built + built, _c.cells_kept + kept, _c.cells_dropped + dropped
   _c.emitters, _c.parts, _c.missing, _c.unmapped = emitters, parts, missing, unmapped
   _lights = lights
   _c.lights = #lights
   local pipeline = false
   pcall(function() pipeline = V._deps.pipeline_ok() end)
   V.client_fx(pipeline and {} or lit_ids)
   V.sync_volumes(pipeline and lights or {})
   V.refresh_lights()
end

function V._attach(store)
   V._trace = store:trace_data('aoc v1309 lamps')
      :on_changed(function()
         _b('store', 1)
         _data = store:get_data()
         if not pcall(V.refresh) then _c.faults = _c.faults + 1 end
      end)
      :push_object_state()
   _c.attached = _c.attached + 1
end

-- the emitter places last built, per particle file (at most `limit` each), for the cell's placement check
function V.places(limit)
   local out = {}
   for file, list in pairs(V._last_per or {}) do
      local l = {}
      for i = 1, math.min(#list, limit or 2000) do
         local em = list[i]
         l[i] = { math.floor(em[1] * 1000 + 0.5) / 1000, math.floor(em[2] * 1000 + 0.5) / 1000, math.floor(em[3] * 1000 + 0.5) / 1000 }
      end
      out[file] = l
   end
   return out
end

-- offline tests only: the queue, the live area nodes and the volume mesh builder
function V._pending_for_tests() return _pending end
function V._snap_for_tests() return _snap end
function V._nodes_for_tests()
   local out = {}
   for _, cell in pairs(_cells) do for _, n in ipairs(cell.nodes) do out[#out + 1] = n end end
   return out
end
function V._vol_mesh_for_tests(list) return _vol_mesh(list) end

function V.state()
   return { on = (_data and _data.on) and 1 or 0, gen = _data and _data.gen or -1, built_gen = _built_gen, nodes = _node_count(), cells_built = _c.cells_built, cells_kept = _c.cells_kept,
            cells_dropped = _c.cells_dropped, same_set = _c.same_set, empty_held = _c.empty_held,
            builds = _c.builds, emitters = _emitter_count(), parts = _node_count(), missing = _c.missing, unmapped = _c.unmapped,
            keepers = _c.keepers, pending = (function() local n = 0; for _ in pairs(_pending) do n = n + 1 end; return n end)(),
            deltas_built = _c.deltas_built, consolidated = _c.consolidated, delta_cells = _delta_cells, mutable = V._mut and 1 or 0,
            faults = _c.faults, attached = _c.attached, lights = _c.lights, volumes = _c.volumes, vol_builds = _c.vol_builds, cone = _c.cone,
            vol_nodes = _c.vol_nodes, vol_deferred = _c.vol_deferred, vol_shows = _c.vol_shows, vol_hides = _c.vol_hides,
            vol_tick_us_max = _c.vol_tick_us_max, rank_us_max = _c.rank_us_max, rank_reused = _c.rank_reused or 0, rank_new = _c.rank_new or 0,
            refreshes = _c.refreshes, refresh_us_max = _c.refresh_us_max, scans = _c.scans, scan_us_max = _c.scan_us_max,
            collects = _c.collects, collect_us_max = _c.collect_us_max,
            chg_new = _c.chg_new, chg_gone = _c.chg_gone, chg_effect = _c.chg_effect, chg_presence = _c.chg_presence,
            chg_moved = _c.chg_moved, scan_unplaced = _c.scan_unplaced,
            areas_built = _c.areas_built, area_deferred = _c.area_deferred, pending_us_max = _c.pending_us_max,
            follows = _c.follows, turned = _c.turned, follow_us = _c.follow_us, follow_us_max = _c.follow_us_max,
            fx_started = _c.fx_started, fx_stopped = _c.fx_stopped,
            view = _look[1], view_build = _look[4], looks = _c.looks, chg_wall = _c.chg_wall, chg_cut = _c.chg_cut, cut = _cut_now and 1 or 0 }
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1309c_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1309_fix', true) == false then
      log:always('PATCH v1309c_fix SKIPPED (kill switch mods.aoc.v1309_fix=false)')
      return
   end
   local okm, map = pcall(V._deps.map)
   if not okm or type(map) ~= 'table' or type(map.files) ~= 'table' then
      log:always('PATCH v1309c_fix SKIPPED (lamp particle map missing)')
      return
   end
   _installed = true
   V._keep_on = radiant.util.get_config('v1309_keep_materials', true) ~= false
   V._deltas_on = radiant.util.get_config('v1309_area_deltas', true) ~= false
   V._follow_on = radiant.util.get_config('v1310_follow', true) ~= false
   _radiant.call('aoc:v1309_get_store'):done(function(r)
      if r and r.store then
         if not pcall(V._attach, r.store) then _c.faults = _c.faults + 1 end
      end
   end)
   V._deps.interval('aoc v1309 places', V.CHECK_MS, function()
      if not pcall(V.refresh) then _c.faults = _c.faults + 1 end
   end)
   V._deps.interval('aoc v1310 rank', V.RANK_MS, function()
      if not pcall(V.refresh_lights) then _c.faults = _c.faults + 1 end
   end)
   if V._follow_on then
      local ok, trace = pcall(V._deps.frame, function()
         if not pcall(V.follow) then _c.faults = _c.faults + 1 end
      end)
      if ok then V._frame = trace else V._follow_on = false; _c.faults = _c.faults + 1 end
   end
   V._view_on = radiant.util.get_config('v1309_view', true) ~= false
   if V._view_on then
      local function look() if not pcall(V.look) then _c.faults = _c.faults + 1 end end
      local ok = pcall(function()
         V._listeners = { V._deps.listen(radiant, 'stonehearth:building_vision_mode_changed', look),
                          V._deps.listen(radiant, 'stonehearth:ui_mode_changed', look),
                          V._deps.listen(stonehearth.camera, 'stonehearth:camera:update', function() if _look[1] == 1 then look() end end) }
      end)
      if ok then look() else V._view_on = false; _c.faults = _c.faults + 1 end
   end
   -- the queued area rebuilds, a budget's worth per tick; nothing to do most of the time
   V._deps.interval('aoc v1309 areas', V.PENDING_MS, function()
      if V._view_on and _data and _data.on and not pcall(V.watch_cut) then _c.faults = _c.faults + 1 end
      if next(_pending) or _delta_cells > 0 then
         local t0 = _us()
         if not pcall(V.work_pending) then _c.faults = _c.faults + 1 end
         _took(t0, 'pending_us_max', 'pending_us')
      end
   end)
   log:always('PATCH v1309c_fix INSTALLED (draws the particle tracks of the lamps the server swapped, one mesh per particle file)')
   if not V._keep_on then log:always('V1309C materials unload with their last mesh (mods.aoc.v1309_keep_materials=false)') end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file eedd6446
