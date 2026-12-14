--[[
   V-286 XYZRulerWidget rebuilds rulers per pixel despite an
   unchanged voxel (gate v286_fix, default ON since 0.89.0 by Alviun's
   decision 2026-10-23; it was default ON after G-1131 and OFF from
   2026-10-12; client-local; mods.aoc.v286_fix=false is the kill switch).

   The range selector's brick work sits behind
   `brick ~= self._last_brick`, but `self:_update()` runs AFTER that
   gate on every mouse move (range_selector.lua:525-593), and
   _update_ruler calls set_points, which unconditionally tears down and
   recreates the mesh and text node (xyz_ruler_widget.lua:34-63,
   :151-255) even when the voxel and length are identical.

   Contract form (VERIFIED V-286): do NOT gate _update or set_points.
   Wrap ONLY XYZRulerWidget:_recreate_render_node, i.e. after the stock
   setter has already written _start, _finish, _normal, _dimension,
   label and colour. Invalidate before the original call and commit
   only after success. An unknown body anywhere on the widget's
   rebuild surface runs stock.

   Snapshot (G-1130): raw typed values, never strings. Points, the
   dim vector and the camera forward must be native Point3/Point3f and
   the colour a native Color4 (userdata carrying the metatable of a
   freshly built one); components are finite numbers compared with the
   IEEE zeros kept apart. Dimension is x/y/z, the label nil or a
   string, _hidden exactly false; the base node and the effective
   parent (base or RenderRootNode) are compared with rawequal. The
   render and text nodes of the committed rebuild are bound to the
   snapshot: a reuse needs those same objects still in the slots, alive,
   and a text node exactly when a label was given. Any other form runs
   stock.

   Why the whole camera forward and not just its sign: stock only reads
   the sign of forward.x/forward.z, and only when the dimension is 'y'
   (:163-172). Keying on the full vector is strictly more conservative
   -- it can only cause extra rebuilds, never a stale one.
]]

local V286 = {}

local CLASS = 'stonehearth_ace.services.client.selection.xyz_ruler_widget'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v286'))
local _installed = false
local _c = { calls = 0, skipped = 0, cell_skipped = 0, rebuilt = 0, delivered = 0,
             miss_no_sig = 0, miss_first = 0, miss_changed = 0, miss_node = 0, no_commit = 0,
             probe_throws = 0, probe_dead = 0, probe_indeterminate = 0, err = 0 }
V286.counters = _c
-- Weak-keyed per widget: { snap, render, text } of the last committed stock rebuild.
local _memo = setmetatable({}, { __mode = 'k' })
V286.memo = _memo
-- Set by the HOST cell: skips on real widgets then book cell_skipped, never the receipt.
V286._in_cell = false

-- ACE xyz_ruler_widget.lua bodies the skip relies on: name -> { first line, last line, string.dump body hash }.
-- unclasslib keeps the user destroy as __user_destroy; 'destroy' resolves to whichever slot carries it.
V286.PINS = {
   set_points = { 34, 63, 'e4231165:667' },
   set_color = { 65, 67, '0631640b:116' },
   hide = { 69, 74, 'c7467b09:163' },
   show = { 76, 81, '3ba91d1a:187' },
   _destroy_render_nodes = { 83, 92, 'e026b38e:237' },
   _add_quad = { 94, 121, '511890af:1013' },
   _add_triangle = { 123, 141, 'bf61adfa:809' },
   _get_length = { 143, 145, '81a4ad29:233' },
   _recreate_render_node = { 151, 255, '31f3ca99:2800' },
   destroy = { 25, 27, '8789c3e5:112' },
}

function V286.body_hash(fn)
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

-- Raw equality that keeps the IEEE zeros apart (tostring(-0) is '-0').
function V286.same(a, b)
   if type(a) ~= type(b) then return false end
   if type(a) == 'number' then return a == b and (a ~= 0 or 1 / a == 1 / b) end
   return rawequal(a, b)
end
local _same = V286.same

-- The production forms: native Point3/Point3f/Color4 by the metatable of a freshly built value, nodes as userdata,
-- the live camera and RenderRootNode. Raises when the csg forms are not the expected native shape.
function V286.native_forms()
   local csg = _radiant.csg
   local p = csg.Point3(0, 0, 0)
   assert(type(p) == 'userdata', 'Point3 is not native: ' .. type(p))
   local pmt = getmetatable(p)
   assert(pmt ~= nil and rawequal(getmetatable(csg.Point3(1, 2, 3)), pmt), 'Point3 metatable not shared')
   local fmt = false
   if csg.Point3f ~= nil then
      local okf, q = pcall(csg.Point3f, 0.5, 0, 0)
      if okf and type(q) == 'userdata' and getmetatable(q) ~= nil
         and rawequal(getmetatable(q), getmetatable(csg.Point3f(1, 2, 3))) then
         fmt = getmetatable(q)
      end
   end
   local c = csg.Color4(0, 0, 0, 128)
   assert(type(c) == 'userdata', 'Color4 is not native: ' .. type(c))
   local cmt = getmetatable(c)
   assert(cmt ~= nil and rawequal(getmetatable(csg.Color4(1, 2, 3, 4)), cmt), 'Color4 metatable not shared')
   return {
      point = function(v)
         if type(v) ~= 'userdata' then return false end
         local m = getmetatable(v)
         return rawequal(m, pmt) or (fmt ~= false and rawequal(m, fmt))
      end,
      color = function(v) return type(v) == 'userdata' and rawequal(getmetatable(v), cmt) end,
      node = function(v) return type(v) == 'userdata' end,
      root = function() return rawget(_G, 'RenderRootNode') end,
      forward = function() return _radiant.renderer.get_camera():get_forward() end,
   }
end

-- The raw inputs stock _recreate_render_node reads (:151-255), or nil when any of them has a form whose equality
-- cannot be proved; nil always rebuilds.
local function _snap(self, label, forms)
   local s
   local ok = pcall(function()
      if not rawequal(self._hidden, false) then return end
      local dim = self._dimension
      if dim ~= 'x' and dim ~= 'y' and dim ~= 'z' then return end
      if label ~= nil and type(label) ~= 'string' then return end
      local base = self._base_node
      local parent = base
      if base == nil then
         parent = forms.root()
      elseif not forms.node(base) then
         return
      end
      if not forms.node(parent) then return end
      local t, n = {}, 0
      local function pt(p)
         if not forms.point(p) then return false end
         local x, y, z = p.x, p.y, p.z
         if not (_finite(x) and _finite(y) and _finite(z)) then return false end
         t[n + 1], t[n + 2], t[n + 3] = x, y, z
         n = n + 3
         return true
      end
      if not (pt(self._start) and pt(self._finish) and pt(self._normal) and pt(self._dim_vector)) then return end
      local col = self._line_color
      if not forms.color(col) then return end
      local r, g, b, a = col.r, col.g, col.b, col.a
      if not (_finite(r) and _finite(g) and _finite(b) and _finite(a)) then return end
      t[n + 1], t[n + 2], t[n + 3], t[n + 4] = r, g, b, a
      n = n + 4
      if not pt(forms.forward()) then return end
      t[n + 1], t[n + 2], t[n + 3], t[n + 4] = dim, label, base, parent
      t.n = n + 4
      s = t
   end)
   if not ok then
      _c.err = _c.err + 1
      return nil
   end
   return s
end
V286.snap = _snap

local function _snap_same(a, b)
   if a.n ~= b.n then return false end
   for i = 1, a.n do
      if not _same(a[i], b[i]) then return false end
   end
   return true
end

-- Fail-closed liveness (G-531): a node counts as alive only when it has
-- the admitted node form and nothing says otherwise. A throwing
-- is_valid() is not evidence of life, so it forces a rebuild.
local function _node_alive(node, forms)
   if node == nil or not forms.node(node) then return false end
   if node.is_valid == nil then return true end
   local ok, v = pcall(function() return node:is_valid() end)
   if not ok then
      -- A handled, expected outcome that forces a rebuild, not an
      -- internal fault of this module.
      _c.probe_throws = _c.probe_throws + 1
      return false
   end
   -- G-531/G-532: only a literal true counts. An explicit false is
   -- positive evidence the node is DEAD; nil or a non-boolean is no
   -- evidence either way. Both force a rebuild.
   if v == false then
      _c.probe_dead = _c.probe_dead + 1
      return false
   end
   if v ~= true then
      _c.probe_indeterminate = _c.probe_indeterminate + 1
      return false
   end
   return true
end

-- The committed nodes are still the ones in the slots and alive; a text
-- node exactly when a label was given (stock :251-254).
local function _nodes_ok(self, label, memo, forms)
   local ok, res = pcall(function()
      local r, t = self._render_node, self._text_node
      if not rawequal(r, memo.render) or not rawequal(t, memo.text) then return false end
      if not _node_alive(r, forms) then return false end
      if label ~= nil then return _node_alive(t, forms) end
      return t == nil
   end)
   if not ok then
      _c.err = _c.err + 1
      return false
   end
   return res == true
end

-- The nodes a finished stock rebuild left, or nil when they do not have
-- the shape a reuse could rely on.
local function _committable(self, label, forms)
   local r, t = self._render_node, self._text_node
   if r == nil or not forms.node(r) then return nil end
   if label ~= nil then
      if t == nil or not forms.node(t) then return nil end
   elseif t ~= nil then
      return nil
   end
   return r, t
end

-- Applies the reuse to a widget-shaped table using whatever bodies it
-- currently carries. Body pins are the caller's job, so the cell can
-- drive this exact code against a synthetic widget (deps.cell books
-- cell_skipped, never the receipt).
local function _apply(RW, deps)
   local old = RW._recreate_render_node
   local forms = deps.forms

   RW._recreate_render_node = function(self, label)
      _c.calls = _c.calls + 1
      local s = _snap(self, label, forms)
      local memo = _memo[self]

      -- Invalidate BEFORE the original call: if anything below throws
      -- or only partially rebuilds, the next call cannot reuse.
      _memo[self] = nil

      if s == nil then
         _c.miss_no_sig = _c.miss_no_sig + 1
      elseif memo == nil then
         _c.miss_first = _c.miss_first + 1
      elseif not _snap_same(memo.snap, s) then
         _c.miss_changed = _c.miss_changed + 1
      elseif not _nodes_ok(self, label, memo, forms) then
         _c.miss_node = _c.miss_node + 1
      else
         -- Everything stock would read is unchanged and the committed
         -- nodes are in place: the rebuild would reproduce them.
         _memo[self] = memo
         if deps.cell or V286._in_cell then
            _c.cell_skipped = _c.cell_skipped + 1
         else
            _c.skipped = _c.skipped + 1
            -- One bounded receipt per VM at the first real delivery.
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V286 DELIVERED #1 unchanged ruler render node reused (stock rebuilt it per pixel)')
            end
         end
         return
      end

      local r = old(self, label)
      -- Commit only after the original returned normally, with every
      -- input unchanged across it and the nodes it left in place.
      if s ~= nil then
         local s2 = _snap(self, label, forms)
         local rn, tn = _committable(self, label, forms)
         if s2 ~= nil and _snap_same(s, s2) and rn ~= nil then
            _memo[self] = { snap = s, render = rn, text = tn }
         else
            _memo[self] = nil
            _c.no_commit = _c.no_commit + 1
         end
      end
      _c.rebuilt = _c.rebuilt + 1
      return r
   end
end

local function _install()
   local RW = radiant.mods.require(CLASS)
   assert(type(RW) == 'table', 'XYZRulerWidget missing')
   assert(rawget(RW, '_sperf_v286') == nil, 'already patched')
   -- unclasslib renames a registered class's own `destroy` to
   -- `__user_destroy` (unclasslib.lua:88,:285-295).
   local dname = (type(rawget(RW, 'destroy')) ~= 'function'
      and type(rawget(RW, '__user_destroy')) == 'function') and '__user_destroy' or 'destroy'
   for name, pin in pairs(V286.PINS) do
      local key = (name == 'destroy') and dname or name
      local fn = rawget(RW, key)
      assert(type(fn) == 'function', key .. ' missing on the class')
      local d = debug.getinfo(fn, 'S')
      local h = V286.body_hash(fn)
      assert(tostring(d.short_src):find('xyz_ruler_widget', 1, true) and d.linedefined == pin[1]
         and d.lastlinedefined == pin[2] and h == pin[3],
         key .. ' is not the pinned body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-'
         .. tostring(d.lastlinedefined) .. ' ' .. tostring(h))
   end
   local forms = V286.native_forms()
   RW._sperf_v286 = true
   _apply(RW, { forms = forms })

   log:always('PATCH v286_fix INSTALLED (ruler render node reused when the typed snapshot of points, dim vector, normal, dimension, label, colour, base/parent node identity and camera forward is unchanged and the committed nodes are still in place)')
end

-- V286CELL (gate v286_cell): drives the production _apply mechanism
-- against a synthetic widget whose rebuilds are directly countable.
-- Points and colours are the VM's native csg values; the node form is
-- cell-owned (a modelled boundary -- the HOST cell observes real nodes).
local function _run_cell()
   local fails = {}
   -- G-531: the leg count is derived from the assertions actually run.
   local legs = 0
   local function check(cond, name)
      legs = legs + 1
      if not cond then fails[#fails + 1] = name end
   end

   local native = V286.native_forms()
   local P3, C4 = _radiant.csg.Point3, _radiant.csg.Color4
   local NODES = setmetatable({}, { __mode = 'k' })
   local function mknode(name)
      local n = { destroyed = false }
      if name then setmetatable(n, { __tostring = function() return name end }) end
      NODES[n] = true
      return n
   end
   local forward = P3(1, 0, 0)
   local root = mknode('root')
   local forms = {
      point = native.point,
      color = native.color,
      node = function(v) return NODES[v] == true end,
      root = function() return root end,
      forward = function() return forward end,
   }
   local deps = { cell = true, forms = forms }

   local rebuilds = 0
   -- Models stock :151-255: tear down, stop when hidden, a mesh node and
   -- a text node only when a label was supplied.
   local function raw_rebuild(self, label)
      rebuilds = rebuilds + 1
      if self._render_node then self._render_node.destroyed = true; self._render_node = nil end
      if self._text_node then self._text_node.destroyed = true; self._text_node = nil end
      if self._hidden then return end
      self._render_node = mknode()
      if label then self._text_node = mknode() end
   end
   local fake = { _recreate_render_node = raw_rebuild }
   _apply(fake, deps)

   local base_a = mknode('node')
   local base_b = mknode('node')
   local function widget()
      return {
         _start = P3(0, 0, 0),
         _finish = P3(5, 0, 0),
         _normal = P3(0, 0, 1),
         _dim_vector = P3(1, 0, 0),
         _line_color = C4(0, 0, 0, 128),
         _dimension = 'x',
         _hidden = false,
         _base_node = base_a,
         _recreate_render_node = fake._recreate_render_node,
      }
   end
   local skipped0, delivered0 = _c.skipped, _c.delivered

   local ok, err = pcall(function()
      local w = widget()

      -- 1) First call always rebuilds; identical repeats do not.
      rebuilds = 0
      w:_recreate_render_node('5')
      check(rebuilds == 1, 'first call rebuilds')
      w:_recreate_render_node('5')
      w:_recreate_render_node('5')
      check(rebuilds == 1, 'identical repeat calls reuse the nodes')

      -- 2) A moved point rebuilds.
      w._finish = P3(6, 0, 0)
      w:_recreate_render_node('6')
      check(rebuilds == 2, 'a changed finish point rebuilds')

      -- 3) A changed label rebuilds.
      w:_recreate_render_node('other')
      check(rebuilds == 3, 'a changed label rebuilds')

      -- 4) A changed colour rebuilds.
      w:_recreate_render_node('other')
      check(rebuilds == 3, 'settled again')
      w._line_color = C4(255, 0, 0, 128)
      w:_recreate_render_node('other')
      check(rebuilds == 4, 'a changed colour rebuilds')

      -- 5) A moved CAMERA rebuilds even with everything else identical.
      w:_recreate_render_node('other')
      check(rebuilds == 4, 'settled again')
      forward = P3(-1, 0, 0)
      w:_recreate_render_node('other')
      check(rebuilds == 5, 'a changed camera forward rebuilds')

      -- 6) A changed base node rebuilds.
      w:_recreate_render_node('other')
      check(rebuilds == 5, 'settled again')
      w._base_node = base_b
      w:_recreate_render_node('other')
      check(rebuilds == 6, 'a changed base node rebuilds')

      -- 7) A missing render node forces a rebuild.
      w:_recreate_render_node('other')
      check(rebuilds == 6, 'settled again')
      local mn0 = _c.miss_node
      w._render_node = nil
      w:_recreate_render_node('other')
      check(rebuilds == 7, 'a missing render node rebuilds')
      check(_c.miss_node == mn0 + 1, 'the missing node is counted as such')

      -- 8) A missing TEXT node rebuilds when a label was supplied.
      w:_recreate_render_node('other')
      check(rebuilds == 7, 'settled again')
      local mn1 = _c.miss_node
      w._text_node = nil
      w:_recreate_render_node('other')
      check(rebuilds == 8, 'a missing text node rebuilds when labelled')
      check(_c.miss_node == mn1 + 1, 'the missing text node is counted')

      -- 9) A label-less widget does not demand a text node.
      local u = widget()
      rebuilds = 0
      u:_recreate_render_node(nil)
      u:_recreate_render_node(nil)
      check(rebuilds == 1, 'an unlabelled ruler still reuses without a text node')

      -- 10) Hidden always reaches stock so the nodes are torn down.
      local h = widget()
      rebuilds = 0
      h:_recreate_render_node('5')
      check(rebuilds == 1, 'first call on the hide fixture rebuilds')
      local ns_h = _c.miss_no_sig
      h._hidden = true
      h:_recreate_render_node('5')
      check(rebuilds == 2, 'hiding reaches stock')
      check(_c.miss_no_sig == ns_h + 1, 'a hidden widget has no snapshot')
      check(h._render_node == nil, 'stock tore the nodes down')

      -- 11) show() after hide must rebuild rather than reuse.
      h._hidden = false
      h:_recreate_render_node('5')
      check(rebuilds == 3, 'show rebuilds after a hide')

      -- 12) A non-native point can never be reused.
      local b = widget()
      rebuilds = 0
      b:_recreate_render_node('5')
      local ns0 = _c.miss_no_sig
      b._start = { x = 0, y = 0, z = 0 }
      b:_recreate_render_node('5')
      b:_recreate_render_node('5')
      check(rebuilds == 3, 'a plain-table point always runs stock')
      check(_c.miss_no_sig >= ns0 + 2, 'the non-native point is counted')

      -- 13) A throwing rebuild must leave no reusable snapshot.
      local t = widget()
      rebuilds = 0
      t:_recreate_render_node('5')
      local boom = { marker = 'v286 cell sentinel' }
      local boomer = { _recreate_render_node = function() error(boom, 0) end }
      _apply(boomer, deps)
      t._recreate_render_node = boomer._recreate_render_node
      -- The label must CHANGE, otherwise the wrapper legitimately
      -- reuses and the throwing body is never reached.
      local tok, terr = pcall(function() t:_recreate_render_node('changed') end)
      check(tok == false and terr == boom, 'the throw propagates unchanged')
      check(_memo[t] == nil, 'a throwing rebuild leaves no reusable snapshot')

      -- 14) A THROWING is_valid() must be treated as dead, not alive.
      local iv = widget()
      rebuilds = 0
      iv:_recreate_render_node('5')
      check(rebuilds == 1, 'is_valid fixture built once')
      iv:_recreate_render_node('5')
      check(rebuilds == 1, 'and reuses while the nodes report healthy')
      iv._render_node.is_valid = function() error('render is_valid boom', 0) end
      iv:_recreate_render_node('5')
      check(rebuilds == 2, 'a throwing render-node is_valid forces a rebuild')

      -- 15) Same for the text node.
      local iv2 = widget()
      rebuilds = 0
      iv2:_recreate_render_node('5')
      iv2:_recreate_render_node('5')
      check(rebuilds == 1, 'text fixture settled')
      iv2._text_node.is_valid = function() error('text is_valid boom', 0) end
      iv2:_recreate_render_node('5')
      check(rebuilds == 2, 'a throwing text-node is_valid forces a rebuild')

      -- 16) A node reporting is_valid()==false is dead too.
      local iv3 = widget()
      rebuilds = 0
      iv3:_recreate_render_node('5')
      iv3:_recreate_render_node('5')
      check(rebuilds == 1, 'false-valid fixture settled')
      local pd0 = _c.probe_dead
      iv3._render_node.is_valid = function() return false end
      iv3:_recreate_render_node('5')
      check(rebuilds == 2, 'a node reporting is_valid()==false forces a rebuild')
      check(_c.probe_dead == pd0 + 1, 'an explicit false is counted as DEAD, not indeterminate')

      -- 17) is_valid() returning NIL is an absence of evidence (G-532).
      local iv4 = widget()
      rebuilds = 0
      iv4:_recreate_render_node('5')
      iv4:_recreate_render_node('5')
      check(rebuilds == 1, 'nil-valid fixture settled')
      local pi0 = _c.probe_indeterminate
      iv4._render_node.is_valid = function() return nil end
      iv4:_recreate_render_node('5')
      check(rebuilds == 2, 'a nil is_valid() forces a rebuild')
      check(_c.probe_indeterminate == pi0 + 1, 'the nil result is counted as indeterminate')

      -- 18) So is a non-boolean truthy return.
      local iv5 = widget()
      rebuilds = 0
      iv5:_recreate_render_node('5')
      iv5:_recreate_render_node('5')
      check(rebuilds == 1, 'non-bool fixture settled')
      local pi1 = _c.probe_indeterminate
      iv5._render_node.is_valid = function() return 'yes' end
      iv5:_recreate_render_node('5')
      check(rebuilds == 2, 'a non-boolean is_valid() forces a rebuild')
      check(_c.probe_indeterminate == pi1 + 1, 'the non-boolean result is counted as indeterminate')

      -- 19) A literal true is still accepted.
      local iv6 = widget()
      rebuilds = 0
      iv6:_recreate_render_node('5')
      iv6._render_node.is_valid = function() return true end
      iv6._text_node.is_valid = function() return true end
      iv6:_recreate_render_node('5')
      check(rebuilds == 1, 'a literal true is_valid() still permits reuse')

      -- G-1130 counter-arms.
      -- 20) The label string 'nil' then nil: stock rebuilds and drops the text node.
      local ln = widget()
      rebuilds = 0
      ln:_recreate_render_node('nil')
      ln:_recreate_render_node(nil)
      check(rebuilds == 2, "label 'nil' -> nil rebuilds")
      check(ln._text_node == nil, "label 'nil' -> nil leaves no text node")

      -- 21) Two distinct base objects with one tostring rebuild.
      local bo = widget()
      rebuilds = 0
      bo:_recreate_render_node('5')
      check(tostring(base_a) == tostring(base_b), 'the two bases share one tostring')
      bo._base_node = base_b
      bo:_recreate_render_node('5')
      check(rebuilds == 2, 'a different base object with the same tostring rebuilds')

      -- 22) The committed render node swapped for another live node rebuilds.
      local sw = widget()
      rebuilds = 0
      sw:_recreate_render_node('5')
      sw._render_node = mknode()
      sw:_recreate_render_node('5')
      check(rebuilds == 2, 'a swapped render node rebuilds')

      -- 23) The committed text node swapped rebuilds.
      local sx = widget()
      rebuilds = 0
      sx:_recreate_render_node('5')
      sx._text_node = mknode()
      sx:_recreate_render_node('5')
      check(rebuilds == 2, 'a swapped text node rebuilds')

      -- 24) A stray text node on an unlabelled ruler rebuilds.
      local st = widget()
      rebuilds = 0
      st:_recreate_render_node(nil)
      st._text_node = mknode()
      st:_recreate_render_node(nil)
      check(rebuilds == 2, 'a stray text node without a label rebuilds')

      -- 25) A non-native colour always runs stock.
      local nc = widget()
      nc._line_color = { r = 0, g = 0, b = 0, a = 128 }
      rebuilds = 0
      nc:_recreate_render_node('5')
      nc:_recreate_render_node('5')
      check(rebuilds == 2, 'a plain-table colour always runs stock')

      -- 26) A non-native camera forward always runs stock.
      local nf = widget()
      forward = { x = 1, y = 0, z = 0 }
      rebuilds = 0
      nf:_recreate_render_node('5')
      nf:_recreate_render_node('5')
      check(rebuilds == 2, 'a plain-table camera forward always runs stock')
      forward = P3(1, 0, 0)

      -- 27) An unknown dimension always runs stock.
      local nd = widget()
      nd._dimension = 'w'
      rebuilds = 0
      nd:_recreate_render_node('5')
      nd:_recreate_render_node('5')
      check(rebuilds == 2, 'an unknown dimension always runs stock')

      -- 28) A non-string label always runs stock.
      local nl = widget()
      rebuilds = 0
      nl:_recreate_render_node(5)
      nl:_recreate_render_node(5)
      check(rebuilds == 2, 'a number label always runs stock')

      -- 29) _hidden that is not exactly false always runs stock.
      local hn = widget()
      hn._hidden = nil
      rebuilds = 0
      hn:_recreate_render_node('5')
      hn:_recreate_render_node('5')
      check(rebuilds == 2, 'a nil _hidden always runs stock')

      -- 30) No base: the effective parent is the root; a replaced root rebuilds.
      local nb = widget()
      nb._base_node = nil
      rebuilds = 0
      nb:_recreate_render_node('5')
      nb:_recreate_render_node('5')
      check(rebuilds == 1, 'a baseless ruler reuses under the same root')
      root = mknode('root')
      nb:_recreate_render_node('5')
      check(rebuilds == 2, 'a replaced root rebuilds')

      -- 31) The dim vector alone changing rebuilds.
      local dv = widget()
      rebuilds = 0
      dv:_recreate_render_node('5')
      dv._dim_vector = P3(-1, 0, 0)
      dv:_recreate_render_node('5')
      check(rebuilds == 2, 'a changed dim vector rebuilds')

      -- 32) An input changed during the rebuild is never committed.
      local mut = {}
      mut._recreate_render_node = function(self, label)
         raw_rebuild(self, label)
         self._finish = P3(9, 0, 0)
      end
      _apply(mut, deps)
      local mw = widget()
      mw._recreate_render_node = mut._recreate_render_node
      rebuilds = 0
      local nc0 = _c.no_commit
      mw:_recreate_render_node('5')
      check(_memo[mw] == nil and _c.no_commit == nc0 + 1, 'an input mutated by the rebuild is not committed')
      mw:_recreate_render_node('5')
      check(rebuilds == 2, 'so the next identical call rebuilds')
   end)

   if not ok then error(err) end
   -- Provenance: the cell's skips never book the product counter or the receipt.
   check(_c.skipped == skipped0 and _c.delivered == delivered0 and _c.cell_skipped > 0, 'cell skips book cell_skipped only')

   log:always('V286CELL %s legs=%d calls=%d cell_skipped=%d skipped=%d rebuilt=%d miss[no_sig=%d first=%d changed=%d node=%d] no_commit=%d probe_throws=%d probe_dead=%d probe_indet=%d err=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', legs, _c.calls, _c.cell_skipped, _c.skipped, _c.rebuilt,
      _c.miss_no_sig, _c.miss_first, _c.miss_changed, _c.miss_node, _c.no_commit,
      _c.probe_throws, _c.probe_dead, _c.probe_indeterminate, _c.err,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V286.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local want_cell = radiant.util.get_config('v286_cell', false)
   -- Default ON again since 0.89.0 (Alviun 2026-10-23, CR-36); mods.aoc.v286_fix=false is the kill switch.
   if radiant.util.get_config('v286_fix', true) == false then
      log:always('PATCH v286_fix SKIPPED (kill switch mods.aoc.v286_fix=false)')
   else
      local ok, err = pcall(_install)
      if not ok then
         -- A refused live seam must not suppress the cell: the cell
         -- drives a synthetic widget and stays a valid mechanism proof.
         log:always('PATCH v286_fix SKIPPED err=' .. tostring(err))
      else
         pcall(function()
            local PC = require 'lib.perf_counters'
            PC.register('v286', _c)
         end)
      end
   end
   if want_cell == true or want_cell == 'true' then
      -- The cell is synthetic apart from the VM's csg values: it runs
      -- INLINE at install rather than waiting for a world-ready event.
      local okc, errc = pcall(_run_cell)
      if not okc then log:always('V286CELL FAIL err=%s', tostring(errc)) end
   end
end

return V286
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c7c78176
