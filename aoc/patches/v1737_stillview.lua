--[[
   V-1737 Still things that neither show nor shade the picture are not drawn (kill switch mods.aoc.v1737_fix=false).
   Client-local: every player's own camera decides on that player's own computer, nothing is sent.

   The engine picks what to draw by 256 x 256 block cells, so a town's trees, crops and furniture are drawn far outside the
   picture. A thing hidden through its visibility override handle (the one the game's underground view uses; a thing is
   drawn only when every handle says so) leaves the draw queue without its model being rebuilt.

   Measured on Ottoman, 1920 x 1080, speed 1, 2026-12-27 (cells_fix_20261227_114012): frame time -28 % at 40 blocks from
   the town, about -20 % at 90 and -10 % at 180, six pairs of pictures at three sun heights the same to the pixel.

   Which things: children of the world's root container (followed as subterranean_view_service.lua follows them) and of the
   houses' walls, floors and roofs (a house's furniture hangs there: 1,078 things in Ottoman, most of the gain) that are an
   item, a placed item or a resource node by their own JSON. Never one with an AI, a lamp, a workshop or a fire, a
   ghost, or one with an effect running (light, smoke or a sound the player should have), see KEEP and _busy.

   A thing is drawn when
     - the box of its 16-block chunk meets the view, widened by a margin, down to the lowest ground there is (what stands
       above a visible column, as snow, rain and a noon shadow, counts too), or
     - the box swept by the sun's shadow does: resource nodes always, other things inside V-1003's item window, and
       everything everywhere when AOC's shadows are not the ones drawn, or
     - it stands within a lamp's reach (LAMP) of the view, where a lamp could throw its shadow into it.
   The shadow's slope is the sun shader's own (never under MIN_SLOPE). Without a known camera or sun everything is drawn.

   The houses' walls, floors and roofs too (1.4.0, Alviun 2026-12-28; control bit mods.aoc.v1737_houses=false). The game
   draws a house part's shadow from a node of its own at the world's root (structure_renderer.lua:76-93), and once V-1503
   has given that node all the casting, the drawn part serves the picture alone: its own box decides (HOUSE_HIDE,
   HOUSE_SHOW). A part V-1503 left as it was follows the rule above. What hangs on a part is hidden with it, so a part is
   left out only when each thing on it could be: the furniture by the rule above, a lamp, fire or workshop by that rule and
   by its light's reach (LIGHT), a figure or a running effect other than a lamp's never. They are judged in a set of their
   own (_H): wide boxes among the furniture's would keep more furniture drawn.
   Measured by turns, 1920 x 1080: camera at rest 40 blocks from the town 0.10 ms of 3.3 in Ottoman and 0.04 of 3.0 in
   New Sumter, nothing sure at 110 or in motion; as many long frames as without while the camera turns, slides and zooms,
   and eight pairs of pictures the same to the pixel (cells_fix_20261228_194258 and _200009).
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1737'))

local V = {}
V.CHUNK, V.CELL = 16, 128
V.HIDE, V.SHOW = 14, 6        -- blocks outside the view before a chunk is left out / comes back
V.LAMP = 16
V.MIN_SLOPE = 0.12            -- aoc_sun_direct.shader AOC_W_MIN_SLOPE
V.HIDE_BUDGET = 16            -- things left out per frame (one chunk may pass it); coming back is never held up
V.HIDE_MOVING = 48            -- the same while the camera moves, for whole cells only
V.SPARE = 3                   -- blocks kept in hand before a hidden thing could show
V.MAY, V.MAY_MOVING = 4, 16   -- blocks moved before a shown one is tried again
V.NEAR = 4                    -- blocks the camera goes before the distances to the cells are reckoned again
V.QUOTA = 2                   -- cells tried so per frame
V.CALM_S = 0.25               -- a camera that has stood this long is at rest
V.WAY, V.FAR = 1, 300         -- blocks the picture may have moved, this far away, before the cells are looked at again
V.REST_S, V.WORK_S = 0.05, 0.008   -- or this long: a camera at rest / things still to leave out
V.VIEW_S = 0.25               -- between readings of the field of view
V.WIN = 8                     -- blocks V-1003's window is widened by
V.RECHECK_S = 1 / 60          -- between two things looked at again (moved, grown, an effect started)
V.TREE_H, V.TREE_R = 26, 7    -- the least height and reach a resource node / anything else is taken to have
V.LOW_H, V.LOW_R = 8, 4
V.BIG = 64                    -- a model box larger than this is not believed
V.HOUSE_HIDE, V.HOUSE_SHOW = 8, 4   -- as HIDE and SHOW, for the houses' parts
V.LIGHT = 25                  -- how far a lamp or a fire shines at most (animatedlights: lamp_long 24)

local floor, max, min, abs, sqrt = math.floor, math.max, math.min, math.abs, math.sqrt
local _c = { things = 0, hidden = 0, judges = 0, hides = 0, shows = 0, readds = 0, no_view = 0, no_sun = 0, handle_err = 0, no_box = 0, faults = 0, houses = 0, houses_hidden = 0 }
V.counters = _c

---------------------------------------------------------------- the rule (pure: show(id) and hide(id) do the work)
-- hs, ss = margins of its own instead of HIDE and SHOW
function V.new(show, hide, hs, ss)
   local S = { cells = {}, things = {}, n = 0, hidden = 0, looks = 0, more = false }

   -- h = how far the thing reaches up, r = sideways from its place; casts = its shadow counts everywhere. bx = its own
   -- sides { x0, z0, x1, z1 }, used instead of r: one that does not cast then counts by what is seen of it alone while AOC
   -- draws the shadows, and with casts = 'light' always (the box is as far as it shines)
   function S.add(id, x, y, z, h, r, casts, bx)
      if S.things[id] then S.remove(id) end
      local ck = floor(x / V.CELL) * 100000 + floor(z / V.CELL)
      local cell = S.cells[ck]
      if not cell then
         cell = { key = ck, w = V.CELL, x0 = floor(x / V.CELL) * V.CELL, z0 = floor(z / V.CELL) * V.CELL, lo = 1e9, top = -1e9, r = 0, parts = {}, n = 0, hidden = 0, age = 0, due = 0, seen = -1e9 }
         S.cells[ck] = cell
         S.list = nil
      end
      local kx, kz = floor((x - cell.x0) / V.CHUNK), floor((z - cell.z0) / V.CHUNK)
      local pk = (kx * 8 + kz) * 3 + (casts == 'light' and 2 or casts and 1 or 0)
      local p = cell.parts[pk]
      if not p then
         p = { key = pk, x0 = cell.x0 + kx * V.CHUNK, z0 = cell.z0 + kz * V.CHUNK, lo = 1e9, top = -1e9, r = 0, casts = casts, own = bx and (casts == 'light' and 'always' or not casts) or false, ids = {}, n = 0, off = false, due = 0, cell = cell }
         cell.parts[pk] = p
         cell.n = cell.n + 1
      end
      p.ids[id] = true
      p.n = p.n + 1
      p.lo, p.top, p.r = min(p.lo, y), max(p.top, y + h), max(p.r, r)
      cell.lo, cell.top, cell.r = min(cell.lo, y), max(cell.top, y + h), max(cell.r, r)
      if bx then
         for _, o in ipairs({ p, cell }) do
            o.bx0, o.bz0, o.bx1, o.bz1 = min(o.bx0 or 1e9, bx[1]), min(o.bz0 or 1e9, bx[2]), max(o.bx1 or -1e9, bx[3]), max(o.bz1 or -1e9, bx[4])
         end
      end
      p.due, cell.due, cell.seen, S.at = 0, 0, -1e9, nil
      S.things[id] = p
      S.n = S.n + 1
      if casts ~= 'light' and (not S.floor or y < S.floor + 3) then S.floor = min(S.floor or 1e9, y - 3) end
      if p.off then S.hidden = S.hidden + 1; hide(id) end
   end

   function S.remove(id)
      local p = S.things[id]
      if not p then return end
      S.things[id] = nil
      S.n = S.n - 1
      p.ids[id] = nil
      p.n = p.n - 1
      if p.off then S.hidden = S.hidden - 1; show(id) end
      if p.n == 0 then
         local cell = p.cell
         if p.off then cell.hidden = cell.hidden - 1 end
         cell.parts[p.key] = nil
         cell.n = cell.n - 1
         if cell.n == 0 then S.cells[cell.key] = nil; S.list = nil end
      end
   end

   local function turn(p, off)
      if p.off == off then return end
      p.off = off
      p.cell.hidden = p.cell.hidden + (off and 1 or -1)
      S.hidden = S.hidden + (off and p.n or -p.n)
      for id in pairs(p.ids) do if off then hide(id) else show(id) end end
   end

   -- 0 outside, 1 crossing, 2 inside, and how many blocks the view may move before that is no longer so; m = the margin
   -- the view is widened by
   local function box(P, x0, y0, z0, x1, y1, z1, m)
      local x, y, z, hx, hy, hz = (x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2, (x1 - x0) / 2, (y1 - y0) / 2, (z1 - z0) / 2
      local out, in_ = 0, 1e9
      for i = 1, 5 do
         local p = P[i]
         local mid, half = p[1] * x + p[2] * y + p[3] * z + p[4] + m, p[5] * hx + p[6] * hy + p[7] * hz
         if mid + half < out then
            out = mid + half
         elseif mid - half < in_ then
            in_ = mid - half
         end
      end
      if out < 0 then return 0, -out end
      if in_ < 0 then return 1, 0 end
      return 2, in_
   end

   -- What each judgement needs. P = V.planes(): five planes, unit normals into the view; sun = { x, y, z } towards the
   -- light or nil (none); win = { x0, z0, size } V-1003's item window, or nil when AOC does not draw the shadows
   local P, win, lo, sx, sz, slope, budget
   function S.view(planes, sun, w)
      P, win, lo, sx, sz, slope = planes, w, S.floor or 0, 0, 0, nil
      if sun and sun[2] > 0 then
         local h = sqrt(sun[1] * sun[1] + sun[3] * sun[3])
         slope = max(sun[2] / max(h, 1e-4), V.MIN_SLOPE)
         if h > 1e-4 then sx, sz = -sun[1] / h, -sun[3] / h end
      end
   end

   -- 0 not needed, 1 needed in part, 2 inside the picture; and the blocks as box() gives them
   local function needed(o, w, m, casts)
      S.looks = S.looks + 1
      local r = o.r
      local x0, z0, x1, z1 = o.x0 - r, o.z0 - r, o.x0 + w + r, o.z0 + w + r
      if o.bx0 then x0, z0, x1, z1 = o.bx0, o.bz0, o.bx1, o.bz1 end
      if o.own and (win or o.own == 'always') then return box(P, x0, o.lo, z0, x1, o.top, z1, m) end
      local a, far = box(P, x0, min(o.lo, lo), z0, x1, o.top, z1, m)
      if a > 0 then return a, far end
      local g, near = V.WIN, true
      if win then
         local d = max(win[1] - g - x1, x0 - win[1] - win[3] - g, win[2] - g - z1, z0 - win[2] - win[3] - g)
         near = d <= 0
         if not near and d < far then far = d end
      end
      if near then
         local L = V.LAMP
         local v, d = box(P, x0 - L, o.lo - L, z0 - L, x1 + L, o.top + L, z1 + L, m)
         if v > 0 then return 1, 0 end
         if d < far then far = d end
      end
      if slope and (casts or near) then
         local l = (o.top - lo) / slope
         local ex, ez = sx * l, sz * l
         local v, d = box(P, x0 + min(ex, 0), min(o.lo, lo), z0 + min(ez, 0), x1 + max(ex, 0), o.top, z1 + max(ez, 0), m)
         if v > 0 then return 1, 0 end
         if d < far then far = d end
      end
      return 0, far
   end

   -- age = the blocks the picture's edge can have moved at a cell so far; due = the age at which something left out there
   -- could be needed; seen = the age at which its shown things were last tried

   -- something left out may be needed: only the chunks whose time has come
   local function bring_back(c)
      local age, due = c.age, 1e9
      if c.hidden == c.n then
         local a, far = needed(c, V.CELL, hs or V.HIDE, true)
         if a == 0 then c.due = age + far + (hs or V.HIDE) - V.SPARE return end
      end
      for _, p in pairs(c.parts) do
         if p.off then
            if p.due <= age then
               local v, far = needed(p, V.CHUNK, ss or V.SHOW, p.casts)
               if v > 0 then turn(p, false); c.seen = -1e9 else p.due = age + far + (ss or V.SHOW) - V.SPARE end
            end
            if p.off and p.due < due then due = p.due end
         end
      end
      c.due = due
   end

   -- something shown may be left out; m = how far outside the view it must be. While the camera moves only whole cells are
   -- tried, far outside, so that what the camera soon comes to does not go and come. True when the budget ran out.
   local function leave_out(c, m, whole)
      local a, far = needed(c, V.CELL, m, true)
      local age, more = c.age, false
      c.seen = whole and -1e9 or age
      if a == 2 or (whole and a == 1) then return false end
      for _, p in pairs(c.parts) do
         if not p.off then
            local v, d = a, far
            if a == 1 then v, d = needed(p, V.CHUNK, m, p.casts) end
            if v == 0 then
               if budget > 0 then
                  turn(p, true); budget = budget - p.n
                  p.due = age + d + m - V.SPARE
                  if p.due < c.due then c.due = p.due end
               else
                  more = true
               end
            end
         end
      end
      if more then c.seen = -1e9 end
      return more
   end

   -- One frame's work. way and turned are what the camera has gone since the last call, in blocks and radians.
   function S.step(way, turned, px, pz, moving)
      if not S.list then S.list = {}; for _, c in pairs(S.cells) do S.list[#S.list + 1] = c end end
      local list, n = S.list, 0
      budget = V.HIDE_BUDGET
      -- how far away the tip of each cell's longest shadow is, at most: reckoned again when the camera has gone NEAR blocks,
      -- the light has turned or something new has come
      local at = S.at
      if not at or abs(px - at[1]) + abs(pz - at[2]) > V.NEAR or slope ~= at[3] or lo ~= at[4] then
         S.at = { px, pz, slope, lo }
         for i = 1, #list do
            local c = list[i]
            local dx, dz = max(c.x0 - px, px - c.x0 - V.CELL, 0) + V.CELL, max(c.z0 - pz, pz - c.z0 - V.CELL, 0) + V.CELL
            c.tip = sqrt(dx * dx + dz * dz) + V.NEAR + (c.bx0 and c.r or 0) + (slope and (c.top - lo) / slope or 0)
         end
      end
      for i = 1, #list do
         local c = list[i]
         c.age = c.age + way + turned * c.tip
         if c.hidden > 0 and c.age >= c.due then bring_back(c); n = n + 1 end
      end
      local first, room, m, gap = S.cursor or 0, V.QUOTA, moving and V.HIDE_MOVING or hs or V.HIDE, moving and V.MAY_MOVING or V.MAY
      S.more = false
      for i = 1, #list do
         local k = (first + i - 1) % #list + 1
         local c = list[k]
         if c.hidden < c.n and (c.age - c.seen >= gap) and not (moving and c.tried and c.age - c.tried < gap) then
            if room == 0 or budget <= 0 then S.more = true break end
            room, S.cursor, n = room - 1, k, n + 1
            c.tried = c.age
            if leave_out(c, m, moving) then S.more = true end
         end
      end
      return n
   end

   function S.again()
      for _, c in pairs(S.cells) do
         c.due, c.seen, c.tried = 0, -1e9, nil
         for _, p in pairs(c.parts) do p.due = 0 end
      end
   end

   -- V-1003's window took another size: only the cells it has newly reached can have something to bring back
   function S.reached(new, old)
      local g = V.WIN
      for _, c in pairs(S.cells) do
         local x0, z0, x1, z1 = c.x0 - c.r, c.z0 - c.r, c.x0 + V.CELL + c.r, c.z0 + V.CELL + c.r
         if c.bx0 then x0, z0, x1, z1 = c.bx0, c.bz0, c.bx1, c.bz1 end
         if x1 > new[1] - g and x0 < new[1] + new[3] + g and z1 > new[2] - g and z0 < new[2] + new[3] + g
            and not (x0 >= old[1] and x1 <= old[1] + old[3] and z0 >= old[2] and z1 <= old[2] + old[3]) then
            c.due = 0
            for _, p in pairs(c.parts) do p.due = 0 end
         end
      end
   end

   function S.all_shown()
      for _, c in pairs(S.cells) do for _, p in pairs(c.parts) do turn(p, false) end end
   end
   return S
end

-- the view's planes from the camera's place, its forward and left unit vectors and the tangents of half its field of view
function V.planes(px, py, pz, fx, fy, fz, lx, ly, lz, tx, ty)
   local ux, uy, uz = fy * lz - fz * ly, fz * lx - fx * lz, fx * ly - fy * lx
   local P = {}
   local function add(a, b, c)
      local n = sqrt(a * a + b * b + c * c)
      a, b, c = a / n, b / n, c / n
      P[#P + 1] = { a, b, c, -(a * px + b * py + c * pz), abs(a), abs(b), abs(c) }
   end
   add(tx * fx - lx, tx * fy - ly, tx * fz - lz)
   add(tx * fx + lx, tx * fy + ly, tx * fz + lz)
   add(ty * fx - ux, ty * fy - uy, ty * fz - uz)
   add(ty * fx + ux, ty * fy + uy, ty * fz + uz)
   add(fx, fy, fz)
   return P
end

---------------------------------------------------------------- the client half
V.HOLD = 'aoc:effects:still_hold'   -- V-776's effect without tracks: nothing to see or hear
V.HOUSE = 'stonehearth:build2:structure'
V.KEEP = { 'stonehearth:ai', 'stonehearth:lamp', 'stonehearth:workshop', 'stonehearth:firepit', 'stonehearth:ghost_form',
           'stonehearth:mining_zone', 'stonehearth:water', 'stonehearth:waterfall', 'stonehearth:build2:blueprint',
           'stonehearth:build2:structure', 'stonehearth:build2:building', 'terrain' }

V._deps = {
   container = function() return radiant._root_entity:add_component('entity_container') end,
   inside = function(e) return e:get_component('entity_container') end,
   json = function(uri) return radiant.resources.load_json(uri) end,
   ai_packs = function(e) return radiant.entities.get_entity_data(e, 'stonehearth:ai_packs', false) end,
   location = function(e) return radiant.entities.get_world_location(e) end,
   -- a house part's own shape: what structure_renderer.lua draws, and the signal it draws anew on
   shape = function(e) return e:get_component('destination'):get_region():get():get_bounds() end,
   grown = function(e, fn)
      return e:get_component('region_collision_shape'):trace_region('aoc v1737', _radiant.dm.TraceCategories.ASYNC_TRACE):on_changed(fn)
   end,
   picture_only = function(id) return require('patches.v1503_wholeshadow').picture_only(id) end,
   render = function(e) return _radiant.client.get_render_entity(e) end,
   thing = function(id) return radiant.get_entity(id) end,
   camera = function() local c = stonehearth.camera; return c:get_position(), c:get_forward() end,
   left = function() return stonehearth.camera:get_left() end,
   frustum = function(p, f) return require('patches.v1112_camera')._deps.frustum(p, f) end,
   sky = function() return stonehearth.sky_renderer and stonehearth.sky_renderer._celestials end,
   -- read on every frame: which way the engine wants to be asked is found out once
   screen = function()
      local s = _radiant.renderer.screen
      if V._dot == nil then V._dot = pcall(function() return s.get_width() end) end
      if V._dot then return s.get_width(), s.get_height() end
      return s:get_width(), s:get_height()
   end,
   window = function() return require('patches.v1003_hshadow').item_window() end,
   now = function() return rawget(_G, '_host'):get_realtime_us() / 1e6 end,
   frames = function(fn) return _radiant.client.trace_render_frame():on_frame_start('aoc v1737', fn) end,
}

local _S, _H, _trace, _frame
-- id -> { kind, parent, x, y, z, h, r }; on a house part also s_off and h_off (_S and _H need it no more), clear = both.
-- The thing itself is asked for when it is looked at (_thing): the last step of the client's garbage collection walks every
-- engine object a table holds, in one frame, and a kept reference to each tree is a third of them on a large map.
-- kind 'node' and 'thing' are left out themselves; 'light' and 'stay' only hold their house part
local _ents = {}
local _order, _listed, _cursor = {}, {}, 1
local _handle, _shown = {}, {}
local _owed = {}      -- handles the engine did not take back: they may still hide their thing
-- the walls, floors and roofs: id -> { e, trace, grown, box, own; off = _H needs it no more, open = things on it that are
-- not clear, hid = left out }
local _houses = {}
local _kinds = {}     -- uri -> 'node', 'thing', 'house' or false
local _pose = nil         -- the last frame's camera, the way it has gone, the field of view and the light
local _looked = 0         -- when a thing was last looked at again

-- by the thing's own JSON; false = never left out
function V._kind(uri)
   local k = _kinds[uri]
   if k ~= nil then return k end
   k = false
   local ok, j = pcall(V._deps.json, uri)
   local c = ok and type(j) == 'table' and j.components
   if type(c) == 'table' then
      if c['stonehearth:resource_node'] or c['stonehearth:renewable_resource_node'] then k = 'node'
      elseif c.item or c['stonehearth:entity_forms'] then k = 'thing' end
      for _, name in ipairs(V.KEEP) do if c[name] ~= nil then k = false end end
      if c[V.HOUSE] ~= nil then k = 'house' end
   end
   _kinds[uri] = k
   return k
end

local function _busy(e)
   local el = e:get_component('effect_list')
   if not el then return false end
   for _, eff in el:each_effect() do
      if eff:get_name() ~= V.HOLD then return true end
   end
   return false
end

local function _size(e, kind, x, y, z)
   local h, r = V.LOW_H, V.LOW_R
   if kind == 'node' then h, r = V.TREE_H, V.TREE_R end
   local ok, b = pcall(function() return V._deps.render(e):get_node():get_aabb() end)
   if ok and b then
      local up, side = b.max.y - y, max(b.max.x - x, x - b.min.x, b.max.z - z, z - b.min.z)
      if up == up and side == side and up < V.BIG and side < V.BIG then h, r = max(h, up + 1), max(r, side + 1) end
   else
      _c.no_box = _c.no_box + 1
   end
   return h, r
end

local function _give_back(h)
   if h and not pcall(function() h:destroy() end) then _c.handle_err = _c.handle_err + 1; _owed[#_owed + 1] = h end
end

local function _settle_owed()
   local list = _owed
   _owed = {}
   for _, h in ipairs(list) do _give_back(h) end
end

local function _thing(id)
   local ok, e = pcall(V._deps.thing, id)
   return ok and e and e:is_valid() and e or nil
end

local function _see(id, on)
   local h = _handle[id]
   if not h then
      if on then return end
      local ok, re = pcall(V._deps.render, _houses[id] and _houses[id].e or _thing(id))
      if ok and re then ok, h = pcall(function() return re:get_visibility_override_handle() end) end
      if not (ok and h) then _c.handle_err = _c.handle_err + 1 return end
      _handle[id] = h
   end
   if _shown[id] == on then return end
   if pcall(function() h:set_visible(on) end) then
      _shown[id] = on
      if on then _c.shows = _c.shows + 1 else _c.hides = _c.hides + 1 end
   else
      -- without its handle the thing is drawn; one to be left out is tried again when it is next looked at
      _c.handle_err = _c.handle_err + 1
      _handle[id], _shown[id] = nil, nil
      _give_back(h)
   end
end

-- a house part is left out when its own box and everything that hangs on it allow it
local function _wall(id, h)
   local hid = h.off and h.open == 0
   if hid == h.hid then return end
   h.hid = hid
   _c.houses_hidden = _c.houses_hidden + (hid and 1 or -1)
   _see(id, not hid)
end

local function _clear(t)
   local h, c = _houses[t.parent], (t.s_off and t.h_off) or false
   if c == t.clear then return end
   t.clear = c
   if h then h.open = h.open + (c and -1 or 1); _wall(t.parent, h) end
end

-- _S and _H say that id is needed (on) or not
local function _judged(id, on)
   local t = _ents[id]
   if t.kind ~= 'light' then _see(id, on) end
   t.s_off = not on
   if t.parent ~= 0 then _clear(t) end
end
local function _house_judged(id, on)
   local h, t = _houses[id], _ents[id]
   if h then h.off = not on; _wall(id, h) elseif t then t.h_off = not on; _clear(t) end
end

local function _forget(id)
   if _S then _S.remove(id); _H.remove(id) end
   local t = _ents[id]
   _ents[id] = nil
   local house = t and _houses[t.parent]
   if house and not t.clear then house.open = house.open - 1; _wall(t.parent, house) end
   local h = _handle[id]
   _handle[id], _shown[id] = nil, nil
   _give_back(h)
end

local function _place(id, t, e)
   if t.kind == 'stay' then return end
   local p = V._deps.location(e)
   if not p or (_busy(e) and not (t.kind == 'light' and e:get_component('stonehearth:lamp'))) then
      if t.x then _S.remove(id); _H.remove(id); t.x = nil end
      return
   end
   local h, r = _size(e, t.kind, p.x, p.y, p.z)
   if t.x == p.x and t.y == p.y and t.z == p.z and h <= t.h and r <= t.r then
      if t.kind ~= 'light' and _S.things[id].off and _shown[id] ~= false then _see(id, false) end   -- its render entity came late
      return
   end
   if t.x then _c.readds = _c.readds + 1 end
   t.x, t.y, t.z, t.h, t.r = p.x, p.y, p.z, h, r
   _S.add(id, p.x, p.y, p.z, h, r, t.kind == 'node')
   if t.kind == 'light' then
      local l = V.LIGHT + r
      _H.add(id, p.x, p.y - V.LIGHT, p.z, h + 2 * V.LIGHT, l, 'light', { p.x - l, p.z - l, p.x + l, p.z + l })
   end
end

-- a house part whose shape is not known, or too large to be believed, stays drawn
local function _place_house(id, h)
   if not V.HOUSES then return end
   local at, ok, b = V._deps.location(h.e), pcall(V._deps.shape, h.e)
   if not (at and ok and b) or b.max.x - b.min.x > V.BIG or b.max.y - b.min.y > V.BIG or b.max.z - b.min.z > V.BIG then
      if h.box then _H.remove(id); h.box = nil; _c.houses = _c.houses - 1 end
      return
   end
   local oko, own = pcall(V._deps.picture_only, id)
   own = oko and own == true
   local x0, y0, z0, x1, y1, z1 = at.x + b.min.x - 1, at.y + b.min.y - 1, at.z + b.min.z - 1, at.x + b.max.x + 1, at.y + b.max.y + 1, at.z + b.max.z + 1
   local q = h.box
   if q and own == h.own and q[1] == x0 and q[2] == z0 and q[3] == x1 and q[4] == z1 and h.y0 == y0 and h.y1 == y1 then
      if h.hid and _shown[id] ~= false then _see(id, false) end
      return
   end
   if not q then _c.houses = _c.houses + 1 end
   h.box, h.own, h.y0, h.y1 = { x0, z0, x1, z1 }, own, y0, y1
   _H.add(id, (x0 + x1) / 2, y0, (z0 + z1) / 2, y1 - y0, max(x1 - x0, z1 - z0) / 2, not own, h.box)
end

-- parent = the id of what it hangs on, 0 for the world itself; a thing may come to its new place before it leaves the old
local function _follow(container, parent)
   return container:trace_children('aoc v1737')
      :on_added(function(id, e) if not pcall(V._added, id, e, parent) then _c.faults = _c.faults + 1; pcall(_forget, id) end end)
      :on_removed(function(id) pcall(V._removed, id, parent) end)
      :push_object_state()
end

-- a wall gets its container with its first piece of furniture: looked for again in _recheck
local function _enter(id, h)
   local c = not h.trace and V._deps.inside(h.e)
   if c then h.trace = _follow(c, id) end
   if V.HOUSES and not h.grown then
      local ok, t = pcall(V._deps.grown, h.e, function() if _houses[id] == h and not pcall(_place_house, id, h) then _c.faults = _c.faults + 1 end end)
      h.grown = ok and t or nil
   end
   -- without the signal that it grows a part under construction could be missed: it stays drawn
   if h.grown then _place_house(id, h) end
end

local function _leave(id, h)
   if _H then _H.remove(id) end
   if h.hid then _c.houses_hidden = _c.houses_hidden - 1 end
   if h.box then _c.houses = _c.houses - 1 end
   for _, t in ipairs({ h.trace or false, h.grown or false }) do if t then pcall(function() t:destroy() end) end end
   local g = _handle[id]
   _handle[id], _shown[id] = nil, nil
   _give_back(g)
end

function V._removed(id, parent)
   local h = parent == 0 and _houses[id]
   if h then
      _houses[id] = nil
      _leave(id, h)
      for kid, t in pairs(_ents) do if t.parent == id then _forget(kid) end end
      return
   end
   local t = _ents[id]
   if not t then return end
   if t.parent == parent then return _forget(id) end
   local e = _thing(id)
   if e then _place(id, t, e) end
end

function V._added(id, e, parent)
   if not (e and e:is_valid()) then return end
   -- a bed moved from one wall to another can come to the new one before it leaves the old: known anew, at its new place
   if _ents[id] then _forget(id) end
   local kind = V._kind(e:get_uri())
   if kind == 'house' then
      if parent ~= 0 or _houses[id] then return end
      _houses[id] = { e = e, open = 0, off = false, hid = false }
      if not _listed[id] then _listed[id] = true; _order[#_order + 1] = id end
      return _enter(id, _houses[id])
   end
   local figure = e:get_component('stonehearth:ai') or V._deps.ai_packs(e)
   if figure or not kind or e:get_component('stonehearth:ghost_form') then
      if parent == 0 or not V.HOUSES then return end
      kind = figure and 'stay' or 'light'
   end
   _ents[id] = { kind = kind, parent = parent, s_off = false, h_off = kind ~= 'light', clear = false }
   local house = _houses[parent]
   if house then house.open = house.open + 1; _wall(parent, house) end
   if not _listed[id] then _listed[id] = true; _order[#_order + 1] = id end
   _place(id, _ents[id], e)
end

local function _recheck()
   if #_order == 0 then return end
   if _cursor > #_order then _cursor = 1 end
   local id = _order[_cursor]
   local t, h = _ents[id], _houses[id]
   local e = t and _thing(id)
   if h and h.e:is_valid() then
      _cursor = _cursor + 1
      _enter(id, h)
   elseif e then
      _cursor = _cursor + 1
      _place(id, t, e)
   else
      if h then V._removed(id, 0) elseif t then _forget(id) end
      _listed[id] = nil
      _order[_cursor] = _order[#_order]
      _order[#_order] = nil
   end
end

-- towards the light that matters most in the sky: { x, y, z }, nil when there is none, false when its angles are not
-- known (V-1001 records them); Horde turns by y, then x, and the light shines along the turned (0, 0, -1)
function V._sun()
   local top
   for _, o in pairs(V._deps.sky() or {}) do
      if (tonumber(o.importance) or -1) > 0 and (not top or o.importance > top.importance) then top = o end
   end
   if not top then return nil end
   if not top._aoc_v1001_ax then return false end
   local x, y = math.rad(top._aoc_v1001_ax), math.rad(top._aoc_v1001_ay)
   return { math.sin(y) * math.cos(x), -math.sin(x), math.cos(y) * math.cos(x) }
end

local function _show_all()
   _S.all_shown(); _S.again()
   _H.all_shown(); _H.again()
end

function V._tick()
   local now = V._deps.now()
   if now - _looked >= V.RECHECK_S or now < _looked then _looked = now; _recheck() end
   if _owed[1] then _settle_owed() end
   local p, f = V._deps.camera()
   local q = _pose
   if not q then
      q = { px = p.x, py = p.y, pz = p.z, fx = f.x, fy = f.y, fz = f.z, moved = 0, turned = 0, view_at = -1e9, sized_at = now, ex = 0, ez = 0, way = 1e9, idle = 0, gone_at = now - 1 }
      _pose = q
      _S.again(); _H.again()
   end
   local dm = sqrt((p.x - q.px) ^ 2 + (p.y - q.py) ^ 2 + (p.z - q.pz) ^ 2)
   local dt = sqrt((f.x - q.fx) ^ 2 + (f.y - q.fy) ^ 2 + (f.z - q.fz) ^ 2)
   q.px, q.py, q.pz, q.fx, q.fy, q.fz = p.x, p.y, p.z, f.x, f.y, f.z
   q.moved, q.turned, q.way = q.moved + dm, q.turned + dt, q.way + dm + dt * V.FAR
   if dm + dt * V.FAR > 0.02 or now < q.gone_at then q.gone_at = now end
   -- a window that changes shape shows more at once; the camera's own answer may come some frames later
   local sw, sh = V._deps.screen()
   if sw ~= q.sw or sh ~= q.sh then q.sw, q.sh, q.sized_at = sw, sh, now end
   if now - q.view_at >= V.VIEW_S or now < q.view_at or now - q.sized_at < V.VIEW_S then
      q.view_at = now
      local fr, sun = V._deps.frustum(p, f), V._sun()
      if not fr or sun == false then
         q.tx = nil
         if not fr then _c.no_view = _c.no_view + 1 else _c.no_sun = _c.no_sun + 1 end
         return _show_all()
      end
      if not q.tx or abs(fr.tx - q.tx) > 0.01 or abs(fr.ty - q.ty) > 0.01 then _S.again(); _H.again() end
      q.tx, q.ty, q.sun = fr.tx, fr.ty, sun
      -- how far the tip of the longest ordinary shadow has gone counts as a way the camera has gone
      local ex, ez = 0, 0
      if sun and sun[2] > 0 then
         local h = max(sqrt(sun[1] * sun[1] + sun[3] * sun[3]), 1e-4)
         local l = V.TREE_H / max(sun[2] / h, V.MIN_SLOPE)
         ex, ez = sun[1] / h * l, sun[3] / h * l
      end
      q.moved = q.moved + sqrt((ex - q.ex) ^ 2 + (ez - q.ez) ^ 2)
      q.ex, q.ez = ex, ez
   elseif not q.tx then
      return
   elseif q.way < V.WAY and now >= q.idle and now - q.idle < ((_S.more or _H.more) and V.WORK_S or V.REST_S) then
      return
   end
   q.idle, q.way = now, 0
   local win, w = V._deps.window(), q.win
   if (win == nil) ~= (w == nil) then
      _S.again(); _H.again()
   elseif win and win[3] ~= w[3] then
      _S.reached(win, w); _H.reached(win, w)
   elseif win then
      q.moved = q.moved + max(0, sqrt((win[1] - w[1]) ^ 2 + (win[2] - w[2]) ^ 2) - dm)   -- a window that ran ahead of the camera
   end
   q.win = win
   local n, l = sqrt(f.x * f.x + f.y * f.y + f.z * f.z), V._deps.left()
   local planes, moving = V.planes(p.x, p.y, p.z, f.x / n, f.y / n, f.z / n, l.x, l.y, l.z, q.tx, q.ty), now - q.gone_at < V.CALM_S
   if _S.floor and (not _H.floor or _S.floor < _H.floor) then _H.floor = _S.floor end
   _S.view(planes, q.sun, win); _H.view(planes, q.sun, win)
   _c.judges = _c.judges + _S.step(q.moved, q.turned, p.x, p.z, moving) + _H.step(q.moved, q.turned, p.x, p.z, moving)
   q.moved, q.turned = 0, 0
   _c.things, _c.hidden = _S.n, _S.hidden
   if _S.hidden > 0 and not V._delivered then
      V._delivered = true
      log:always('V1737 DELIVERED #1 still things that neither show nor shade the picture are not drawn (%d of %d)', _S.hidden, _S.n)
   end
   if _c.houses_hidden > 0 and not V._delivered_houses then
      V._delivered_houses = true
      log:always('V1737 DELIVERED #2 walls, floors and roofs outside the picture are not drawn (%d of %d)', _c.houses_hidden, _c.houses)
   end
end

function V.start()
   if _S then return end
   V.HOUSES = radiant.util.get_config('v1737_houses', true) ~= false
   _S = V.new(function(id) _judged(id, true) end, function(id) _judged(id, false) end)
   _H = V.new(function(id) _house_judged(id, true) end, function(id) _house_judged(id, false) end, V.HOUSE_HIDE, V.HOUSE_SHOW)
   _trace = _follow(V._deps.container(), 0)
   _frame = V._deps.frames(function()
      if pcall(V._tick) then return end
      _c.faults = _c.faults + 1
      if _c.faults >= 20 then log:always('V1737 STOPPED after %d faults: everything is drawn', _c.faults); V.stop() end
   end)
end

function V.stop()
   if _trace then _trace:destroy(); _trace = nil end
   if _frame then _frame:destroy(); _frame = nil end
   if _S then _S.all_shown(); _H.all_shown() end
   for id, h in pairs(_houses) do _leave(id, h) end
   _houses = {}
   for id in pairs(_ents) do _forget(id) end
   _S, _H, _ents, _order, _listed, _cursor, _pose = nil, nil, {}, {}, {}, 1, nil
end

function V.state() return _S, _H end
function V.house(id) return _houses[id] end
-- cells only: judges until nothing is left to leave out
function V.settle()
   _pose = nil
   for _ = 1, 2000 do V._tick(); if not (_S.more or _H.more) then return end; _pose.way = V.WAY end
end

function V.install(ctx)
   if ctx ~= 'client' or V._installed then return end
   V._installed = true
   if radiant.util.get_config('v1737_fix', true) == false then
      log:always('PATCH v1737_fix SKIPPED (kill switch mods.aoc.v1737_fix=false)')
      return
   end
   -- the ground's own signal: radiant:client:game_joined does not come when a save is loaded from the command line
   local function begin()
      local ok, err = pcall(V.start)
      if not ok then _c.faults = _c.faults + 1; pcall(V.stop); log:always('V1737 STOPPED at its start: everything is drawn (%s)', tostring(err)) end
   end
   if radiant._root_entity then begin() else radiant.events.listen_once(radiant, 'radiant:client:terrain_ready', begin) end
   log:always('PATCH v1737_fix INSTALLED (still things that neither show nor shade the picture are not drawn; client-local)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d6830147
