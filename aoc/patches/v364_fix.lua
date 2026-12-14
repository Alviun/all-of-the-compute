--[[
   V-364 fix (gate v364_fix, default ON since 2026-09-05, kill switch
   mods.aoc.v364_fix=false; client-local renderer, no MP gate): ACE's
   PatrolBannerRenderer:_update_render clears the path node, re-adds every
   line and runs create_buffers on every datastore/UI/highlight poke without
   identity checks (patrol_banner_renderer.lua:112-132,151-166).

   Version-locked replica of :112-132 with a renderer-owned memo:
     - the highlight check (stock :113) ALWAYS runs, and so does the highlight
       outcome (stock :121-125): _do_hilight_check un-highlights the banner on
       every update, so the re-highlight lives OUTSIDE the geometry gate
       (G-873: a memo return must never swallow the re-highlight);
     - an ordered snapshot of every input the GEOMETRY reads -- player match,
       mode verdict, world location, subterranean visibility, path RGBA and
       every path coordinate -- is kept as raw scalars and compared losslessly
       (G-873: no %.3f rounding, 1.0001 and 1.0002 differ);
     - only when the whole snapshot matches the committed one AND the path and
       entity nodes are the ones the last clean rebuild committed is the
       geometry (clear/_create_path/create_buffers) skipped; set_visible and
       the highlight run on every update in stock order (G-1077);
     - the snapshot commits only AFTER the native rebuild completed cleanly;
       any error clears the memo (never poisons) and propagates exactly like
       stock. Unknown body/wrapper -> stock;
     - the fallback path colour is ACE's own {255, 255, 255, 224} (:11);
     - the 60 s summary row is telemetry-only and owned by the module.
   Mutually exclusive with v364_census (one slot owner).
]]

local V364F = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v364fix'))
local _installed = false
local _c = { calls = 0, skipped = 0, rebuilt = 0, nodigest = 0, rehilights = 0, delivered = 0, cell_skips = 0, err = 0 }
V364F.counters = _c
V364F._reporter = nil
-- Cell provenance (G-849): skips driven by the cell are booked in cell_skips
-- and never consume the product receipt.
V364F._in_cell = false

local _memo = setmetatable({}, { __mode = 'k' })

-- ACE patrol_banner_renderer.lua bodies the replica and the skip depend on (G-1077: whole bodies, destroy included;
-- unclasslib keeps the user destroy as __user_destroy): name -> { first line, last line, string.dump body hash }.
V364F.PINS = {
   _update_render = { 112, 132, '67be2eda:1186' },
   _do_hilight_check = { 79, 101, 'fc0d0a36:654' },
   _unhilight = { 103, 110, 'd4af3e02:392' },
   _in_appropriate_mode = { 56, 58, '26e15429:154' },
   _create_path = { 151, 168, '6a8c2ef5:1072' },
   __user_destroy = { 33, 54, 'a690a5f0:540' },
}

function V364F.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _finite(v)
   return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge
end

-- A dense array (keys exactly 1..#t), or nil.
local function _dense(t)
   local n = #t
   local c = 0
   for k in pairs(t) do
      if type(k) ~= 'number' or k < 1 or k > n or k ~= math.floor(k) then return nil end
      c = c + 1
   end
   return c == n and n or nil
end

-- Raw-scalar snapshot of the geometry inputs; `active` is the player/mode verdict (an inactive banner renders an
-- empty, hidden node). Admission (G-1077): the location and every path point give three finite numbers, the path is a
-- dense list of points with get_xyz, the colour is absent or a dense list of 3 or 4 finite numbers. Any other form
-- raises, and the caller then runs the stock rebuild with no memo.
local function _snapshot(self, deps, active)
   local s = { active }
   if not active then
      return s
   end
   local loc = deps.world_location(self)
   if loc then
      local x, y, z = loc:get_xyz()
      assert(_finite(x) and _finite(y) and _finite(z), 'location is not three finite numbers')
      s[#s + 1] = x; s[#s + 1] = y; s[#s + 1] = z
   else
      s[#s + 1] = 'noloc'
   end
   s[#s + 1] = deps.subterranean_visible(self) and true or false
   local data = self._datastore:get_data()
   local col = data.path_color
   if col == nil then
      s[#s + 1] = 'nocolor'
   else
      local n = type(col) == 'table' and _dense(col)
      assert(n == 3 or n == 4, 'path colour is not a dense list of 3 or 4 numbers')
      s[#s + 1] = n
      for i = 1, n do
         assert(_finite(col[i]), 'path colour component is not finite')
         s[#s + 1] = col[i]
      end
   end
   local path = data.path_to_next_banner
   if path == nil then path = {} end
   local n = type(path) == 'table' and _dense(path)
   assert(n, 'path is not a dense list')
   s[#s + 1] = n
   for i = 1, n do
      local p = path[i]
      assert(type(p) == 'userdata' or type(p) == 'table', 'path point of an unknown form')
      local x, y, z = p:get_xyz()
      assert(_finite(x) and _finite(y) and _finite(z), 'path point is not three finite numbers')
      s[#s + 1] = x; s[#s + 1] = y; s[#s + 1] = z
   end
   return s
end

-- Lossless element-wise comparison (numbers compare exactly, never via a
-- formatted string).
local function _same(a, b)
   if type(a) ~= 'table' or type(b) ~= 'table' or #a ~= #b then
      return false
   end
   for i = 1, #a do
      if a[i] ~= b[i] then
         return false
      end
   end
   return true
end
V364F._same = _same

-- Replacement body, seam-injectable for the cell. Stock :112-132 in stock order on every call; a skip drops ONLY the
-- geometry (:114 clear, :126 _create_path, :131 create_buffers) while the highlight check, set_visible and the
-- highlight run as stock (G-1077). A skip also needs the path and entity nodes the last clean rebuild committed.
function V364F._update_render(self, deps)
   _c.calls = _c.calls + 1
   local ignore_hilighting = self:_do_hilight_check()                      -- stock :113, always
   local active = (deps.player_match(self) and self:_in_appropriate_mode()) and true or false

   local okD, snap = pcall(_snapshot, self, deps, active)
   if not okD or snap == nil then
      _c.nodigest = _c.nodigest + 1
      _memo[self] = nil
      snap = nil
   end
   local m = _memo[self]
   local skip = snap ~= nil and m ~= nil and _same(m.snap, snap)
      and rawequal(self._path_node, m.path_node) and rawequal(self._entity_node, m.entity_node)

   local okR, errR = pcall(function()
      if not skip then
         self._path_node:clear()                                           -- stock :114
      end
      if active then
         local data = self._datastore:get_data()                           -- stock :117-119
         local path = data.path_to_next_banner or {}
         local path_color = deps.mk_color(data.path_color)
         self._entity_node:set_visible(true)                               -- stock :121, always
         if not ignore_hilighting then                                     -- stock :122-125, always
            self._is_hilighted = true
            deps.hilight(self, path_color)
            _c.rehilights = _c.rehilights + 1
         end
         if not skip then
            self:_create_path(path, path_color)                            -- stock :126
         end
      else
         self._entity_node:set_visible(false)                              -- stock :128, always
      end
      if not skip then
         self._path_node:create_buffers()                                  -- stock :131
      end
   end)
   if not okR then
      _memo[self] = nil
      _c.err = _c.err + 1
      error(errR, 0)
   end
   if skip then
      if V364F._in_cell then
         _c.cell_skips = _c.cell_skips + 1
      else
         _c.skipped = _c.skipped + 1
         -- One bounded receipt per VM at the first real delivery.
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V364 DELIVERED #1 identical patrol-banner geometry: path rebuffer skipped (visibility and highlight stock)')
         end
      end
      return
   end
   _c.rebuilt = _c.rebuilt + 1
   if snap ~= nil then
      _memo[self] = { snap = snap, path_node = self._path_node, entity_node = self._entity_node }
   end
end

local function _prod_deps()
   local Point3 = _radiant.csg.Point3
   local Color4 = _radiant.csg.Color4
   -- ACE patrol_banner_renderer.lua:11 (alpha 224, G-873).
   local PATH_COLOR = { 255, 255, 255, 224 }
   return {
      player_match = function(self)
         return _radiant.client.get_player_id() == self._entity:get_player_id()
      end,
      world_location = function(self)
         return radiant.entities.get_world_location(self._entity)
      end,
      subterranean_visible = function(self)
         return stonehearth.subterranean_view:is_visible(self._entity)
      end,
      mk_color = function(col)
         return Color4(unpack(col or PATH_COLOR))
      end,
      hilight = function(self, path_color)
         _radiant.client.hilight_entity(self._entity,
            Point3(path_color.r / 255, path_color.g / 255, path_color.b / 255))
      end,
   }
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local PBR = radiant.mods.require('stonehearth_ace.renderers.patrol_banner.patrol_banner_renderer')
   assert(type(PBR) == 'table', 'PatrolBannerRenderer missing')
   assert(rawget(PBR, '_sperf_v364') == nil,
      'v364_census owns the slot -- never run both')
   assert(rawget(PBR, '_sperf_v364f') == nil, 'already installed')
   -- every body the replica and the skip rely on: own slot, source, span and body hash
   for name, pin in pairs(V364F.PINS) do
      local fn = rawget(PBR, name)
      assert(type(fn) == 'function', name .. ' missing on the class')
      local d = debug.getinfo(fn, 'S')
      local h = V364F.body_hash(fn)
      assert(tostring(d.short_src):find('patrol_banner_renderer', 1, true) and d.linedefined == pin[1]
         and d.lastlinedefined == pin[2] and h == pin[3],
         name .. ' is not the pinned body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-'
         .. tostring(d.lastlinedefined) .. ' ' .. tostring(h))
   end
   local old = rawget(PBR, '_update_render')
   PBR._sperf_v364f = true
   PBR._sperf_v364f_old = old

   local deps = _prod_deps()
   PBR._update_render = function(self)
      return V364F._update_render(self, deps)
   end

   -- Telemetry-only summary, owned so a second install never doubles it.
   if V364F._reporter == nil and require('lib.telemetry_gate').enabled() then
      V364F._reporter = radiant.set_realtime_interval('sperf v364fix', 60000, function()
         log:always('V364FIX SUMMARY calls=%d skipped=%d rebuilt=%d rehilights=%d nodigest=%d err=%d',
            _c.calls, _c.skipped, _c.rebuilt, _c.rehilights, _c.nodigest, _c.err)
      end)
   end
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local mkP = function(x, y, z)
      return { get_xyz = function() return x, y, z end }
   end
   local function mk_self()
      local s = {
         cleared = 0, buffers = 0, lines = 0, vis = {}, ev = {},
         hilights = 0, hchecks = 0, hcheck_result = true,
         _entity = {},
         _datastore = { data = { path_to_next_banner = { mkP(1, 2, 3) },
                                 path_color = { 10, 20, 30, 255 } } },
      }
      s._datastore.get_data = function() return s._datastore.data end
      s._path_node = {
         clear = function() s.cleared = s.cleared + 1; s.ev[#s.ev + 1] = 'clear' end,
         add_line = function() s.lines = s.lines + 1 end,
         create_buffers = function() s.buffers = s.buffers + 1; s.ev[#s.ev + 1] = 'buf' end,
      }
      s._entity_node = { set_visible = function(_, v) s.vis[#s.vis + 1] = v; s.ev[#s.ev + 1] = 'vis' end }
      s._do_hilight_check = function() s.hchecks = s.hchecks + 1 return s.hcheck_result end
      s._in_appropriate_mode = function() return true end
      s._create_path = function(self2, path, color)
         s.ev[#s.ev + 1] = 'path'
         for _ in ipairs(path) do s.lines = s.lines + 1 end
      end
      s.loc = mkP(5, 0, 5)
      return s
   end
   local deps = {
      player_match = function() return true end,
      world_location = function(self) return self.loc end,
      subterranean_visible = function() return true end,
      mk_color = function(col) return { r = col[1], g = col[2], b = col[3] } end,
      hilight = function(self) self.hilights = self.hilights + 1; self.ev[#self.ev + 1] = 'hl' end,
   }

   -- Arm 1: first call rebuilds (clear + lines + buffers) and commits.
   local s = mk_self()
   V364F._update_render(s, deps)
   check(s.cleared == 1 and s.buffers == 1 and s.lines == 1 and s.hchecks == 1,
      'arm1: first call rebuilds')

   -- Arm 2: identical inputs -> geometry skipped, highlight check STILL ran.
   V364F._update_render(s, deps)
   check(s.cleared == 1 and s.buffers == 1 and s.hchecks == 2,
      'arm2: identical snapshot skips the geometry, the highlight check runs')

   -- Arm 3: path mutation rebuilds.
   s._datastore.data.path_to_next_banner = { mkP(1, 2, 3), mkP(4, 5, 6) }
   V364F._update_render(s, deps)
   check(s.cleared == 2 and s.buffers == 2 and s.lines == 3,
      'arm3: path mutation rebuilds')

   -- Arm 4: colour mutation rebuilds.
   s._datastore.data.path_color = { 99, 20, 30, 255 }
   V364F._update_render(s, deps)
   check(s.cleared == 3, 'arm4: colour mutation rebuilds')

   -- Arm 5: mode flip rebuilds and hides.
   s._in_appropriate_mode = function() return false end
   V364F._update_render(s, deps)
   check(s.cleared == 4 and s.vis[#s.vis] == false,
      'arm5: mode change rebuilds and hides')

   -- Arm 6: throwing native rebuild never commits; next identical call
   -- rebuilds again (no poison), error propagated.
   local s6 = mk_self()
   local boom = true
   s6._path_node.create_buffers = function()
      if boom then error('native throw', 0) end
      s6.buffers = s6.buffers + 1
   end
   local ok6 = pcall(function() V364F._update_render(s6, deps) end)
   boom = false
   V364F._update_render(s6, deps)
   check(not ok6 and s6.buffers == 1 and s6.cleared == 2,
      'arm6: a throw never commits; the next identical call rebuilds')

   -- Arm 7 (must-alarm): exactly one rebuild per identical pair -- stock
   -- had rebuilt both times.
   local s7 = mk_self()
   V364F._update_render(s7, deps)
   V364F._update_render(s7, deps)
   check(s7.cleared == 1 and s7.buffers == 1,
      'arm7: exactly one rebuild per identical pair (stock: two)')

   -- Arm 8 (G-873): the un-highlight branch (_do_hilight_check false) on an
   -- identical second update skips the geometry but RE-APPLIES the highlight.
   local s8 = mk_self()
   s8.hcheck_result = false
   V364F._update_render(s8, deps)
   V364F._update_render(s8, deps)
   check(s8.cleared == 1 and s8.hilights == 2 and s8._is_hilighted == true,
      'arm8: identical update re-highlights outside the geometry gate (' .. s8.hilights .. ')')

   -- Arm 9 (G-873): a world-location change below the old %.3f resolution
   -- rebuilds (lossless comparison).
   local s9 = mk_self()
   s9.loc = mkP(1.0001, 0, 5)
   V364F._update_render(s9, deps)
   s9.loc = mkP(1.0002, 0, 5)
   V364F._update_render(s9, deps)
   check(s9.cleared == 2, 'arm9: 1.0001 -> 1.0002 rebuilds (' .. s9.cleared .. ')')

   -- Arm 10: a highlight-verdict flip alone changes no geometry: the memo
   -- skips the rebuild while the highlight outcome is still applied.
   local s10 = mk_self()
   V364F._update_render(s10, deps)
   s10.hcheck_result = false
   V364F._update_render(s10, deps)
   check(s10.cleared == 1 and s10.hilights == 1,
      'arm10: verdict flip applies the highlight without a rebuild (' .. s10.cleared .. '/' .. s10.hilights .. ')')

   -- Arm 11 (G-1077): set_visible runs on every update, skipped or not.
   local s11 = mk_self()
   V364F._update_render(s11, deps)
   V364F._update_render(s11, deps)
   check(s11.cleared == 1 and #s11.vis == 2 and s11.vis[2] == true, 'arm11: set_visible(true) on the skipped update too')

   -- Arm 12 (G-1077): a rebuild runs in stock order (:114 clear, :121 visible, :122-125 highlight, :126 path, :131
   -- buffers); a skip keeps visible + highlight in that order and drops the geometry.
   local s12 = mk_self()
   s12.hcheck_result = false
   V364F._update_render(s12, deps)
   V364F._update_render(s12, deps)
   local order = table.concat(s12.ev, ',')
   check(order == 'clear,vis,hl,path,buf,vis,hl', 'arm12: stock order on rebuild and skip (' .. order .. ')')

   -- Arm 13 (G-1077): a path node replaced by another method rebuilds the identical banner.
   local s13 = mk_self()
   V364F._update_render(s13, deps)
   local c13 = s13.cleared
   local old_node = s13._path_node
   s13._path_node = { clear = old_node.clear, add_line = old_node.add_line, create_buffers = old_node.create_buffers }
   V364F._update_render(s13, deps)
   check(s13.cleared == c13 + 1, 'arm13: replaced path node rebuilds')

   -- Arm 14 (G-1077): an inactive banner hides on every update, skipped or not.
   local s14 = mk_self()
   s14._in_appropriate_mode = function() return false end
   V364F._update_render(s14, deps)
   V364F._update_render(s14, deps)
   check(s14.cleared == 1 and #s14.vis == 2 and s14.vis[1] == false and s14.vis[2] == false,
      'arm14: set_visible(false) on the skipped inactive update too')

   -- Arms 15-17 (G-1077 admission): a form outside the contract has no snapshot -- stock rebuild on every call.
   local function stock_every_call(name, mutate)
      local sx = mk_self()
      mutate(sx)
      local n0 = _c.nodigest
      V364F._update_render(sx, deps)
      V364F._update_render(sx, deps)
      check(sx.cleared == 2 and sx.buffers == 2 and _c.nodigest == n0 + 2, name .. ' (' .. sx.cleared .. '/' .. (_c.nodigest - n0) .. ')')
   end
   stock_every_call('arm15: non-dense path runs stock', function(sx)
      sx._datastore.data.path_to_next_banner = { mkP(1, 2, 3), [3] = mkP(4, 5, 6) }
   end)
   stock_every_call('arm16: non-finite path point runs stock', function(sx)
      sx._datastore.data.path_to_next_banner = { mkP(1, 0 / 0, 3) }
   end)
   stock_every_call('arm17: five-component colour runs stock', function(sx)
      sx._datastore.data.path_color = { 1, 2, 3, 4, 5 }
   end)

   log:always('V364FCELL %s arms=17 mode=fix%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- Control leg (fix off): ACE's real _update_render (patrol_banner_renderer.lua:112-132, pinned) on a counting mock
-- banner. Positive control: the identical pair the fix skips is cleared and rebuffered twice.
local function _run_control()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local okA = rawget(_G, 'stonehearth_ace') ~= nil
   local PBR = okA and radiant.mods.require('stonehearth_ace.renderers.patrol_banner.patrol_banner_renderer')
   local f = PBR and rawget(PBR, '_update_render')
   local d = type(f) == 'function' and debug.getinfo(f, 'S')
   check(d and d.short_src:find('patrol_banner_renderer', 1, true) and d.linedefined == 112 and d.lastlinedefined == 132
      and rawget(PBR, '_sperf_v364f') == nil, 'control: the class slot is ACE\'s pinned _update_render')
   local s = { cleared = 0, buffers = 0, vis = 0, paths = 0 }
   local pid = _radiant.client.get_player_id()
   s._entity = { get_player_id = function() return pid end }
   s._datastore = { get_data = function() return { path_to_next_banner = {}, path_color = { 10, 20, 30, 255 } } end }
   s._path_node = { clear = function() s.cleared = s.cleared + 1 end, create_buffers = function() s.buffers = s.buffers + 1 end }
   s._entity_node = { set_visible = function() s.vis = s.vis + 1 end }
   s._do_hilight_check = function() return true end   -- ignore_hilighting: no native highlight on the mock entity
   s._in_appropriate_mode = function() return true end
   s._create_path = function() s.paths = s.paths + 1 end
   local okr = d and pcall(function() f(s); f(s) end)
   check(okr and s.cleared == 2 and s.buffers == 2 and s.vis == 2 and s.paths == 2,
      'control: ACE rebuilds the identical banner twice (' .. s.cleared .. '/' .. s.buffers .. ')')
   log:always('V364FCELL %s arms=2 mode=control%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V364F.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local want_fix = radiant.util.get_config('v364_fix', true) == true
   local want_cell = radiant.util.get_config('v364f_cell', false) == true
   if not want_fix then
      log:always('PATCH v364_fix SKIPPED (kill switch mods.aoc.v364_fix=false)')
   end
   if not want_fix and not want_cell then
      return
   end
   if want_fix then
      local ok, err = pcall(_install)
      log:always('PATCH v364_fix %s%s',
         ok and 'INSTALLED (lossless full-snapshot memo on PatrolBannerRenderer._update_render; highlight outside the gate)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want_cell then
      V364F._in_cell = true
      local okc, errc = pcall(want_fix and _run_cell or _run_control)
      V364F._in_cell = false
      if not okc then
         log:always('V364FCELL FAIL err=%s', tostring(errc))
      end
   end
end

return V364F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cea37d45
