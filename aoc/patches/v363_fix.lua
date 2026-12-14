--[[
   V-363 fix (gate v363_fix, default ON since 2026-09-05, kill switch
   mods.aoc.v363_fix=false; client-local renderer, no MP gate): member churn
   dirty-marks a DefenseZone without touching geometry, yet
   DefenseZoneRenderer:_update recomputes the region and calls
   ZoneRenderer:set_region every time, tearing down and rebuilding the
   designation + ground nodes (zone_renderer.lua:94-99, 246-271) for an
   identical region.

   Owned-instance form (G-873): DefenseZoneRenderer:initialize
   (defense_zone_renderer.lua:19-55) is wrapped so that ONLY the ZoneRenderer
   instance it creates receives an instance-level set_region memo; the global
   ZoneRenderer class and every other zone (stockpile, farm, pasture, ...)
   stay byte-stock. The memo keeps computing the current region every update
   (terrain changes are never missed) and skips ONLY the node rebuilds when
     - every region rect, the hud-view verdict, both designation colours and
       both ground colours as exact RGBA scalars and the coarse-collision flag
       equal the committed snapshot (raw values, no tostring rounding),
     - the parent node is the same object, and
     - the renderer still holds exactly the designation and ground nodes the
       last clean rebuild committed (identity, nil included): a node torn down
       or replaced by another method forces the rebuild.
   The snapshot is typed (G-1077): raw finite rect coordinates and RGBA, the
   coarse-collision value with its type (stock's 0/1 are both truthy), the
   parent identity; any other value runs stock.
   self._region is ALWAYS re-assigned (reference semantics for later readers).
   The snapshot commits only AFTER both regenerates returned cleanly; any
   error clears the memo (never poisons) and propagates exactly like stock.
   set_region, both regenerate helpers, _show_hud_view, DefenseZoneRenderer
   initialize/_update are line-pinned; unknown shapes keep stock. The 60 s
   summary row is telemetry-only and owned. Mutually exclusive with
   v363_census (one slot owner).
]]

local V363F = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v363fix'))
local _installed = false
local _c = { calls = 0, skipped = 0, rebuilt = 0, nodigest = 0, node_dead = 0, owned = 0, delivered = 0, cell_skips = 0, err = 0 }
V363F.counters = _c
V363F._reporter = nil
-- Cell provenance (G-849): skips driven by the cell are booked in cell_skips
-- and never consume the product receipt.
V363F._in_cell = false

local _memo = setmetatable({}, { __mode = 'k' })

local function _finite(v)
   return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge
end

-- Exact colour scalars: a colour is absent (nil) or exactly four finite
-- numbers r/g/b/a; anything else has no snapshot and runs stock.
local function _rgba(out, c)
   if c == nil then
      out[#out + 1] = 'none'
      return
   end
   local r, g, b, a = c.r, c.g, c.b, c.a
   assert(_finite(r) and _finite(g) and _finite(b) and _finite(a), 'colour is not four finite numbers')
   out[#out + 1] = 'rgba'
   out[#out + 1] = r; out[#out + 1] = g; out[#out + 1] = b; out[#out + 1] = a
end

local function _rect_less(p, q)
   for i = 1, 4 do
      if p[i] ~= q[i] then return p[i] < q[i] end
   end
   return false
end

-- Typed snapshot of everything the two node builders read (zone_renderer.lua:
-- 249-252, 267-269): every rect as four raw finite coordinates in a canonical
-- order (no %d: a fraction is never truncated), the hud verdict, four colours,
-- the coarse-collision value with its type (stock stores the number 0 or 1,
-- zone_renderer.lua:18; both are truthy, so a boolean would collapse them) and
-- the parent node identity. A value outside these types raises: stock path.
local function _snapshot(self, region)
   local rects = {}
   for rect in region:each_cube() do
      local t = { rect.min.x, rect.min.y, rect.max.x, rect.max.y }
      for i = 1, 4 do assert(_finite(t[i]), 'region coordinate is not finite') end
      rects[#rects + 1] = t
   end
   table.sort(rects, _rect_less)
   local s = { #rects }
   for i = 1, #rects do
      local t = rects[i]
      s[#s + 1] = t[1]; s[#s + 1] = t[2]; s[#s + 1] = t[3]; s[#s + 1] = t[4]
   end
   s[#s + 1] = self:_show_hud_view() and true or false
   _rgba(s, self._designation_color_interior)
   _rgba(s, self._designation_color_border)
   _rgba(s, self._ground_color_interior)
   _rgba(s, self._ground_color_border)
   local cc = self._use_coarse_collision
   assert(cc == nil or type(cc) == 'boolean' or _finite(cc), 'coarse-collision value of an unknown type')
   s[#s + 1] = type(cc)
   s[#s + 1] = cc == nil and 'nil' or cc
   s[#s + 1] = self._parent_node == nil and 'nil' or self._parent_node
   return s
end
V363F._snapshot = _snapshot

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
V363F._same = _same

-- The renderer must still hold exactly the nodes the last clean rebuild
-- committed: a node torn down or replaced by another method (destroy, colour
-- setters, mode change) means the skip would show the wrong geometry.
local function _nodes_same(self, m)
   return rawequal(self._designation_node, m.designation_node) and rawequal(self._ground_node, m.ground_node)
end
V363F._nodes_same = _nodes_same

-- The replacement body, exposed for the cell (drives mock selves).
function V363F._set_region(self, region, stock_regen_designation, stock_regen_ground)
   _c.calls = _c.calls + 1
   local okD, snap = pcall(_snapshot, self, region)
   if not okD or snap == nil then
      _c.nodigest = _c.nodigest + 1
      _memo[self] = nil
      -- Stock path verbatim (zone_renderer.lua:94-99).
      self._region = region
      stock_regen_designation(self)
      stock_regen_ground(self)
      return self
   end
   local m = _memo[self]
   if m ~= nil and _same(m.snap, snap) then
      local okA, alive = pcall(_nodes_same, self, m)
      if okA and alive then
         if V363F._in_cell then
            _c.cell_skips = _c.cell_skips + 1
         else
            _c.skipped = _c.skipped + 1
            -- One bounded receipt per VM at the first real delivery.
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V363 DELIVERED #1 identical defense-zone region: native rebuild skipped')
            end
         end
         self._region = region   -- reference semantics preserved
         return self
      end
      _c.node_dead = _c.node_dead + 1
   end
   self._region = region
   local okR, errR = pcall(function()
      stock_regen_designation(self)
      stock_regen_ground(self)
   end)
   if not okR then
      _memo[self] = nil   -- never commit on failure
      _c.err = _c.err + 1
      error(errR, 0)
   end
   _c.rebuilt = _c.rebuilt + 1
   -- commit AFTER the clean rebuild, with the node identities it produced
   _memo[self] = { snap = snap, designation_node = self._designation_node, ground_node = self._ground_node }
   return self
end

local function _pin(T, name, src, lo, hi)
   local fn = T[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(src, 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' unknown body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined)
      .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _install()
   local ZR = radiant.mods.require('stonehearth.renderers.zone_renderer')
   local DZ = radiant.mods.require('stonehearth.renderers.defense_zone.defense_zone_renderer')
   assert(type(ZR) == 'table', 'ZoneRenderer missing')
   assert(type(DZ) == 'table', 'DefenseZoneRenderer missing')
   assert(rawget(ZR, '_sperf_v363') == nil,
      'v363_census owns the slot -- never run both')
   assert(rawget(DZ, '_sperf_v363f') == nil, 'already installed')
   local stock_set = _pin(ZR, 'set_region', 'zone_renderer', 94, 99)
   _pin(ZR, '_regenerate_designation_node', 'zone_renderer', 246, 255)
   _pin(ZR, '_regenerate_ground_node', 'zone_renderer', 264, 271)
   _pin(ZR, '_show_hud_view', 'zone_renderer', 234, 237)
   local old_init = _pin(DZ, 'initialize', 'defense_zone_renderer', 19, 55)
   _pin(DZ, '_update', 'defense_zone_renderer', 76, 106)
   DZ._sperf_v363f = true
   DZ._sperf_v363f_old_init = old_init

   local function regen_d(s) s:_regenerate_designation_node() end
   local function regen_g(s) s:_regenerate_ground_node() end

   -- Instance-level memo on the ZoneRenderer this DefenseZone renderer owns;
   -- the class and every other zone renderer stay stock.
   DZ.initialize = function(self, ...)
      local r = old_init(self, ...)
      local ok, err = pcall(function()
         local zr = rawget(self, '_zone_renderer')
         if zr ~= nil and rawget(zr, 'set_region') == nil and zr.set_region == stock_set then
            rawset(zr, '_sperf_v363f_owned', true)
            rawset(zr, 'set_region', function(inst, region)
               return V363F._set_region(inst, region, regen_d, regen_g)
            end)
            _c.owned = _c.owned + 1
         end
      end)
      if not ok then
         _c.err = _c.err + 1
         log:always('V363FIX owner hook failed, zone left stock: %s', tostring(err))
      end
      return r
   end

   if V363F._reporter == nil and require('lib.telemetry_gate').enabled() then
      V363F._reporter = radiant.set_realtime_interval('sperf v363fix', 60000, function()
         log:always('V363FIX SUMMARY owned=%d calls=%d skipped=%d rebuilt=%d node_dead=%d nodigest=%d err=%d',
            _c.owned, _c.calls, _c.skipped, _c.rebuilt, _c.node_dead, _c.nodigest, _c.err)
      end)
   end
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local function color(r, g, b, a) return { r = r, g = g, b = b, a = a } end
   local parent = {}
   local function mk_self(hud)
      local s = {
         _show_hud_view = function() return hud end,
         _designation_color_interior = color(128, 128, 128, 255),
         _designation_color_border = color(128, 128, 128, 255),
         _ground_color_interior = nil, _ground_color_border = nil,
         _use_coarse_collision = 1,   -- stock's form: the number 0 or 1 (zone_renderer.lua:18)
         _parent_node = parent,
      }
      return s
   end
   local function mk_region(rects)
      return {
         each_cube = function()
            local i = 0
            return function()
               i = i + 1
               return rects[i]
            end
         end,
         empty = function() return #rects == 0 end,
      }
   end
   local R = function(x1, y1, x2, y2)
      return { min = { x = x1, y = y1 }, max = { x = x2, y = y2 } }
   end
   local dcount, gcount = 0, 0
   -- The stubs mirror the builders: a designation node exists after a
   -- designation regenerate in hud view; ground nodes need ground colours.
   local rd = function(s) dcount = dcount + 1; s._designation_node = s:_show_hud_view() and {} or nil end
   local rg = function(s) gcount = gcount + 1; s._ground_node = (s._ground_color_interior and s._ground_color_border) and {} or nil end

   -- Arm 1: first call rebuilds and commits.
   local s = mk_self(true)
   local r1 = mk_region({ R(0, 0, 4, 4) })
   V363F._set_region(s, r1, rd, rg)
   check(dcount == 1 and gcount == 1 and s._region == r1, 'arm1: first call rebuilds')

   -- Arm 2: identical content in a NEW object -> skipped, reference still updated.
   local r2 = mk_region({ R(0, 0, 4, 4) })
   V363F._set_region(s, r2, rd, rg)
   check(dcount == 1 and gcount == 1 and s._region == r2,
      'arm2: identical region skipped, reference updated')

   -- Arm 3: changed region rebuilds.
   V363F._set_region(s, mk_region({ R(0, 0, 5, 4) }), rd, rg)
   check(dcount == 2 and gcount == 2, 'arm3: changed region rebuilds')

   -- Arm 4: same region but hud-view flips -> rebuild.
   s._show_hud_view = function() return false end
   V363F._set_region(s, mk_region({ R(0, 0, 5, 4) }), rd, rg)
   check(dcount == 3 and gcount == 3, 'arm4: hud change rebuilds despite the same region')

   -- Arm 5: a throwing rebuild never commits -- the NEXT identical call
   -- rebuilds again (no poisoned cache) and the error propagated.
   local boom = true
   local rdBoom = function(s5)
      if boom then error('regen throw', 0) end
      rd(s5)
   end
   local s5 = mk_self(true)
   local ok5 = pcall(function()
      V363F._set_region(s5, mk_region({ R(1, 1, 2, 2) }), rdBoom, rg)
   end)
   boom = false
   V363F._set_region(s5, mk_region({ R(1, 1, 2, 2) }), rdBoom, rg)
   check(not ok5 and dcount == 4, 'arm5: a throw never commits; the next identical call rebuilds')

   -- Arm 6: snapshot failure -> full stock path, memo cleared.
   local s6 = mk_self(true)
   local bad = { each_cube = function() error('unknown region API', 0) end, empty = function() return false end }
   V363F._set_region(s6, bad, rd, rg)
   check(dcount == 5 and gcount == 5, 'arm6: snapshot failure runs full stock')

   -- Arm 7 (must-alarm): exactly one rebuild per identical pair.
   local s7 = mk_self(true)
   V363F._set_region(s7, mk_region({ R(9, 0, 9, 9) }), rd, rg)
   local before = dcount
   V363F._set_region(s7, mk_region({ R(9, 0, 9, 9) }), rd, rg)
   check(dcount == before, 'arm7: exactly one rebuild per identical pair (stock built two)')

   -- Arm 8 (G-873): a colour COMPONENT change rebuilds (exact RGBA, no tostring).
   local s8 = mk_self(true)
   V363F._set_region(s8, mk_region({ R(2, 2, 3, 3) }), rd, rg)
   local d8 = dcount
   s8._designation_color_border = color(128, 128, 128, 224)
   V363F._set_region(s8, mk_region({ R(2, 2, 3, 3) }), rd, rg)
   check(dcount == d8 + 1, 'arm8: alpha 255 -> 224 rebuilds')

   -- Arm 9 (G-873): a different parent node rebuilds the identical region.
   local d9 = dcount
   s8._parent_node = {}
   V363F._set_region(s8, mk_region({ R(2, 2, 3, 3) }), rd, rg)
   check(dcount == d9 + 1, 'arm9: parent node change rebuilds')

   -- Arm 10 (G-873): a designation node torn down by someone else forces the
   -- rebuild of an otherwise identical region (no invisible zone after a skip).
   local d10 = dcount
   local nd0 = _c.node_dead
   s8._designation_node = nil
   V363F._set_region(s8, mk_region({ R(2, 2, 3, 3) }), rd, rg)
   check(dcount == d10 + 1 and _c.node_dead == nd0 + 1 and s8._designation_node ~= nil,
      'arm10: dead designation node rebuilds despite the identical snapshot')

   -- Arm 11: ground colours make the ground node mandatory for a skip.
   local s11 = mk_self(true)
   s11._ground_color_interior = color(1, 2, 3, 4); s11._ground_color_border = color(1, 2, 3, 4)
   V363F._set_region(s11, mk_region({ R(0, 0, 1, 1) }), rd, rg)
   local g11 = gcount
   s11._ground_node = nil
   V363F._set_region(s11, mk_region({ R(0, 0, 1, 1) }), rd, rg)
   check(gcount == g11 + 1 and s11._ground_node ~= nil, 'arm11: dead ground node rebuilds')

   -- Arm 12 (G-1077): stock's coarse flag 0 -> 1 on an identical region rebuilds (a boolean snapshot collapsed both).
   local s12 = mk_self(true)
   s12._use_coarse_collision = 0
   V363F._set_region(s12, mk_region({ R(3, 3, 4, 4) }), rd, rg)
   local d12 = dcount
   s12._use_coarse_collision = 1
   V363F._set_region(s12, mk_region({ R(3, 3, 4, 4) }), rd, rg)
   check(dcount == d12 + 1, 'arm12: coarse 0 -> 1 rebuilds')

   -- Arm 13 (G-1077): fractional coordinates that %d would truncate to the same integers rebuild.
   local s13 = mk_self(true)
   V363F._set_region(s13, mk_region({ R(0.25, 0, 4, 4) }), rd, rg)
   local d13 = dcount
   V363F._set_region(s13, mk_region({ R(0.75, 0, 4, 4) }), rd, rg)
   check(dcount == d13 + 1, 'arm13: fractional coordinate change rebuilds')

   -- Arm 14 (G-1077): a non-finite colour has no snapshot: every call runs stock, nothing is committed.
   local s14 = mk_self(true)
   s14._designation_color_border = color(0 / 0, 0, 0, 255)
   local d14, n14 = dcount, _c.nodigest
   V363F._set_region(s14, mk_region({ R(5, 5, 6, 6) }), rd, rg)
   V363F._set_region(s14, mk_region({ R(5, 5, 6, 6) }), rd, rg)
   check(dcount == d14 + 2 and _c.nodigest == n14 + 2, 'arm14: non-finite colour runs stock every call')

   -- Arm 15 (G-1077): a node REPLACED (not removed) by another method rebuilds the identical region.
   local s15 = mk_self(true)
   V363F._set_region(s15, mk_region({ R(7, 7, 8, 8) }), rd, rg)
   local d15 = dcount
   s15._designation_node = {}
   V363F._set_region(s15, mk_region({ R(7, 7, 8, 8) }), rd, rg)
   check(dcount == d15 + 1, 'arm15: replaced designation node rebuilds')

   -- Arm 16 (G-1077): an unknown coarse value type has no snapshot (stock path).
   local s16 = mk_self(true)
   s16._use_coarse_collision = 'coarse'
   local d16 = dcount
   V363F._set_region(s16, mk_region({ R(1, 2, 3, 4) }), rd, rg)
   V363F._set_region(s16, mk_region({ R(1, 2, 3, 4) }), rd, rg)
   check(dcount == d16 + 2, 'arm16: unknown coarse type runs stock every call')

   log:always('V363FCELL %s arms=16 mode=fix%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- Control leg (fix off): the stock body (zone_renderer.lua:94-99) on the same mock selves. Positive control: the
-- identical pair the fix skips is rebuilt twice, and the class slot is the pinned stock set_region.
local function _run_control()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local ZR = radiant.mods.require('stonehearth.renderers.zone_renderer')
   local okp = pcall(_pin, ZR, 'set_region', 'zone_renderer', 94, 99)
   check(okp and rawget(ZR, '_sperf_v363') == nil, 'control: class set_region is the pinned stock body')
   local DZ = radiant.mods.require('stonehearth.renderers.defense_zone.defense_zone_renderer')
   check(rawget(DZ, '_sperf_v363f') == nil, 'control: no owner hook installed')
   -- the REAL class body on a counting mock self: identical regions twice
   local dcount, gcount = 0, 0
   local s = {
      _regenerate_designation_node = function(x) dcount = dcount + 1; x._designation_node = {} end,
      _regenerate_ground_node = function(x) gcount = gcount + 1; x._ground_node = nil end,
   }
   local region = { each_cube = function() return function() return nil end end, empty = function() return true end }
   local okr = okp and pcall(function() ZR.set_region(s, region); ZR.set_region(s, region) end)
   check(okr and dcount == 2 and gcount == 2 and s._region == region, 'control: stock set_region rebuilds the identical pair twice')
   log:always('V363FCELL %s arms=3 mode=control%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V363F.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local want_fix = radiant.util.get_config('v363_fix', true) == true
   local want_cell = radiant.util.get_config('v363f_cell', false) == true
   if not want_fix then
      log:always('PATCH v363_fix SKIPPED (kill switch mods.aoc.v363_fix=false)')
   end
   if not want_fix and not want_cell then
      return
   end
   if want_fix then
      local ok, err = pcall(_install)
      log:always('PATCH v363_fix %s%s',
         ok and 'INSTALLED (exact snapshot memo on the DefenseZone-owned ZoneRenderer.set_region instance; other zones stock)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want_cell then
      V363F._in_cell = true
      local okc, errc = pcall(want_fix and _run_cell or _run_control)
      V363F._in_cell = false
      if not okc then
         log:always('V363FCELL FAIL err=%s', tostring(errc))
      end
   end
end

return V363F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3bf4a539
