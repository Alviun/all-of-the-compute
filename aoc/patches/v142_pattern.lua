
local V142 = {}

local _installed = false
-- V-766 pump counters: passes retired by a teardown/new grid from a setter, setter faults kept for retry
local _c766 = { retired = 0, faults = 0 }
V142.counters766 = _c766

V142._dep = {
   place = function(entity, location)
      radiant.terrain.place_entity_at_exact_location(entity, location, { force_iconic = false })
   end,
   turn = function(entity, deg)
      radiant.entities.turn_to(entity, deg)
   end,
}

-- Calculator seam: the exact stock expression; the V-070 cell swaps in
-- a synthetic calculator here.
function V142._mk_calculator(self, size)
   local PatternCalculator = radiant.mods.require('stonehearth_ace.lib.pattern.pattern_calculator')
   return PatternCalculator(self._pattern, self._max_size, self._border)
      :set_rotation(self._rotation):set_size(size.x, size.z)
end

local function _get_re(self, entity)
   local f = self._sperf_v142_get_re
   if f then
      return f(entity)
   end
   return _radiant.client.get_render_entity(entity)
end

local function _apply(re, color)
   re:add_query_flag(_radiant.renderer.QueryFlags.UNSELECTABLE)
   re:get_node():set_can_query(false)
   re:get_node():set_visible(true)
   re:get_model():set_material('materials/always_on_top_obj.material.json', true)
   re:get_model():get_material():set_vector_parameter('widgetColor',
      color.r / 255.0, color.g / 255.0, color.b / 255.0, 0.4)
end

local function _destroy_handle(self)
   if self._sperf_v142_handle then
      self._sperf_v142_handle:destroy()
      self._sperf_v142_handle = nil
   end
end

-- R-142's first pump: drops an entry before _apply succeeds and searches/shifts the list per entry. Kept as the
-- v766_fix=false path.
local function _pump_legacy(self)
   local list = self._sperf_v142_pending
   if not list then
      return
   end
   local snapshot = {}
   for i = 1, #list do
      snapshot[i] = list[i]
   end
   for _, entry in ipairs(snapshot) do
      local re = _get_re(self, entry.entity)
      if re and re:is_valid() then
         for j = #list, 1, -1 do
            if list[j] == entry then
               table.remove(list, j)
               break
            end
         end
         _apply(re, entry.color)
         self._grid_entities[entry.entity] = false
      end
   end
   if #list == 0 then
      _destroy_handle(self)
   end
end

-- V-766: one ordered pass over the entries present at the frame start. An entry leaves the queue only after its
-- setters succeeded; a failing entry stays for the next frame (as stock's own per-entity trace does) while the
-- others still render, and the first error is raised after the pass. Entries enqueued during the pass wait for the
-- next frame. The list identity is the owner token: a teardown or a new grid from inside a setter retires this
-- pass before it writes anything more.
local function _pump_v766(self)
   local list = self._sperf_v142_pending
   if not list then
      return
   end
   local n = #list
   local w = 0
   local first_err = nil
   for i = 1, n do
      local entry = list[i]
      local done = false
      local re = _get_re(self, entry.entity)
      if re and re:is_valid() then
         local ok, err = pcall(_apply, re, entry.color)
         if self._sperf_v142_pending ~= list then
            _c766.retired = _c766.retired + 1
            if not ok then
               error(err, 0)
            end
            return
         end
         if ok then
            self._grid_entities[entry.entity] = false
            done = true
         else
            _c766.faults = _c766.faults + 1
            if first_err == nil then
               first_err = err
            end
         end
      end
      if not done then
         w = w + 1
         list[w] = entry
      end
   end
   -- entries appended during the pass follow the kept ones in their order
   local total = #list
   for j = n + 1, total do
      w = w + 1
      list[w] = list[j]
   end
   for j = total, w + 1, -1 do
      list[j] = nil
   end
   if w == 0 then
      _destroy_handle(self)
   end
   if first_err ~= nil then
      error(first_err, 0)
   end
end

local function _pump(self)
   if V142._v766_on then
      return _pump_v766(self)
   end
   return _pump_legacy(self)
end
V142._pump = _pump

local function _enqueue(self, entity, color)
   if not self._sperf_v142_pending then
      self._sperf_v142_pending = {}
      self._sperf_v142_seq = 0
   end
   self._sperf_v142_seq = self._sperf_v142_seq + 1
   local list = self._sperf_v142_pending
   list[#list + 1] = { entity = entity, color = color, seq = self._sperf_v142_seq }
   if not self._sperf_v142_handle then
      local factory = self._sperf_v142_factory or _radiant.client.trace_render_frame
      self._sperf_v142_handle = factory()
         :on_frame_start('sperf v142 grid pump', function()
            _pump(self)
         end)
   end
end
V142._enqueue = _enqueue

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v142_pattern'), require('lib.ace_version').why('v142_pattern'))

   local PXZ = radiant.mods.require('stonehearth_ace.services.client.selection.pattern_xz_region_selector')
   assert(type(PXZ) == 'table', 'PatternXZRegionSelector saknas')
   assert(rawget(PXZ, '_sperf_v142') == nil, 'already patched')
   local dr = debug.getinfo(PXZ._render_grid_entity_nodes, 'S')
   assert(dr.short_src:find('pattern_xz_region_selector', 1, true)
      and dr.linedefined == 334 and dr.lastlinedefined == 377,
      '_render_grid_entity_nodes moved/wrapped: ' .. tostring(dr.short_src)
      .. '@' .. tostring(dr.linedefined) .. '-' .. tostring(dr.lastlinedefined))
   local dd = debug.getinfo(PXZ._destroy_grid_entities, 'S')
   assert(dd.short_src:find('pattern_xz_region_selector', 1, true)
      and dd.linedefined == 314 and dd.lastlinedefined == 323,
      '_destroy_grid_entities moved/wrapped: ' .. tostring(dd.short_src)
      .. '@' .. tostring(dd.linedefined) .. '-' .. tostring(dd.lastlinedefined))
   assert(type(PXZ._hide_grid_entity_nodes) == 'function', '_hide saknas')
   assert(type(PXZ._get_pattern_entity) == 'function', 'gridbyggaren saknas')
   local dg = debug.getinfo(PXZ._initialize_grid, 'S')
   assert(dg.short_src:find('pattern_xz_region_selector', 1, true)
      and dg.linedefined == 289 and dg.lastlinedefined == 312,
      '_initialize_grid moved/wrapped: ' .. tostring(dg.short_src)
      .. '@' .. tostring(dg.linedefined) .. '-' .. tostring(dg.lastlinedefined))
   local dp = debug.getinfo(PXZ._get_pattern_entity, 'S')
   assert(dp.short_src:find('pattern_xz_region_selector', 1, true)
      and dp.linedefined == 258 and dp.lastlinedefined == 275,
      '_get_pattern_entity moved/wrapped: ' .. tostring(dp.short_src)
      .. '@' .. tostring(dp.linedefined) .. '-' .. tostring(dp.lastlinedefined))
   local PatternCalculator = radiant.mods.require('stonehearth_ace.lib.pattern.pattern_calculator')
   assert(PatternCalculator, 'PatternCalculator saknas')
   local Point3 = _radiant.csg.Point3
   PXZ._sperf_v142 = true

   local v215_on = radiant.util.get_config('v215_fix', true) == true
   V142._v215_on = v215_on
   if v215_on then
      PXZ._initialize_grid = function(self)
         self:_destroy_grid_entities()
         local grid = {}
         local max_size_interior = self._max_size - self._border * 2
         for x = 1, max_size_interior do
            grid[x] = {}
         end
         self._grid = grid
         self._grid_entities = {}
      end
   end

   -- V-070 (gate v070_fix, default off): iterations beyond the live
   -- box are output-free -- the in-box guard below cuts exactly
   -- x > size.x / y > size.z and everything before it is pure -- so
   -- the scan may be bounded to the box. The bound lives HERE because
   -- this replica owns the live body (v326/v187 ownership pattern);
   -- v070_patternbound.lua verifies the composition and owns the
   -- stock-body replica for v142-off worlds.
   local v070_on = radiant.util.get_config('v070_fix', true) == true   -- default on since R-070 (G-739)
   V142._v070_on = v070_on

   PXZ._render_grid_entity_nodes = function(self, box)
      local size = box:get_size()
      local border = self._border
      local max_size = self._max_size
      local xb_max, yb_max = size.x - border * 2, size.z - border * 2
      local color = self._color
      self._pattern_calculator = V142._mk_calculator(self, size)

      self:_hide_grid_entity_nodes()

      local max_size_interior = max_size - border * 2
      local xmax, ymax = max_size, max_size
      if v070_on then
         xmax = math.min(max_size, size.x)
         ymax = math.min(max_size, size.z)
         local V070c = require('patches.v070_patternbound').counters
         V070c.renders = V070c.renders + 1
         V070c.cells_visited = V070c.cells_visited + xmax * ymax
         V070c.cells_saved = V070c.cells_saved + (max_size * max_size - xmax * ymax)
      end
      for x = 1, xmax do
         for y = 1, ymax do
            local rot_x, rot_y = self._pattern_calculator:get_pattern_coords(x, y)
            if rot_x and rot_y then
               local row = self._grid[rot_x]
               local entity = row[rot_y]
               if entity ~= false then
                  local location = box.min + Point3(x - 1, 0, y - 1)
                  if location.x < box.max.x and location.z < box.max.z then
                     if entity == nil then
                        entity = self:_get_pattern_entity(rot_x, rot_y, max_size_interior)
                        row[rot_y] = entity
                     end
                     if entity then
                        V142._dep.place(entity, location)
                        if self._rotate_entities then
                           V142._dep.turn(entity, -self._rotation * 90)
                        end
                        if not self._grid_entities[entity] then
                           self._grid_entities[entity] = true
                           _enqueue(self, entity, color)
                        end
                     end
                  end
               end
            end
         end
      end
   end

   PXZ._destroy_grid_entities = function(self)
      _destroy_handle(self)
      self._sperf_v142_pending = nil
      for entity, render_trace in pairs(self._grid_entities) do
         if render_trace and type(render_trace) ~= 'boolean' then
            render_trace:destroy()   -- Foreign per-entity trace; this should not exist.
         end
         radiant.entities.destroy_entity(entity)
      end
      self._grid_entities = {}
      self._grid = {}
   end
end

-- ==== Cell ================================================================
local function _mk_re(st, name, valid, fault)
   local re
   local function rec(call)
      st.calls[#st.calls + 1] = name .. ':' .. call
   end
   local node = {
      set_can_query = function(_, v) rec('can_query=' .. tostring(v)) end,
      set_visible = function(_, v) rec('visible=' .. tostring(v)) end,
   }
   local material = {
      set_vector_parameter = function(_, key, r, g, b, a)
         rec(string.format('widget=%s:%.2f,%.2f,%.2f,%.2f', key, r, g, b, a))
      end,
   }
   local model = {
      set_material = function(_, m, f)
         -- fault: true for a permanent fault, or { v = bool } switched by the leg
         if fault == true or (type(fault) == 'table' and fault.v) then
            error('v142 injected setter fault')
         end
         rec('material=' .. tostring(m))
      end,
      get_material = function() return material end,
   }
   re = {
      is_valid = function() return valid.v end,
      add_query_flag = function(_, flag) rec('flag=' .. tostring(flag)) end,
      get_node = function() return node end,
      get_model = function() return model end,
   }
   return re
end

local function _mk_self(PXZ)
   local st = { calls = {}, factory_creations = 0 }
   local res = {}   -- entity -> { re, valid = {v=bool}, fault }
   local s = setmetatable({
      _grid_entities = {},
      _sperf_v142_get_re = function(entity)
         local r = res[entity]
         return r and r.re or nil
      end,
      _sperf_v142_factory = function()
         st.factory_creations = st.factory_creations + 1
         local h = { destroys = 0 }
         h.on_frame_start = function(hh, name, cb)
            hh.cb = cb
            st.handle = hh
            return hh
         end
         h.destroy = function(hh) hh.destroys = hh.destroys + 1 end
         return h
      end,
   }, { __index = PXZ })
   local function add_entity(name, valid, fault)
      -- (radiant/modules/entities.lua: 'if entity and entity:is_valid()').
      local e = { name = name, is_valid = function() return false end }
      res[e] = { re = _mk_re(st, name, valid, fault), valid = valid }
      return e
   end
   return s, st, add_entity
end

local function _run_cell(k)
   local PXZ = radiant.mods.require('stonehearth_ace.services.client.selection.pattern_xz_region_selector')
   assert(rawget(PXZ, '_sperf_v142') == true, 'v142_fix ej installerad')
   local RED = { r = 255, g = 0, b = 0 }
   local BLUE = { r = 0, g = 0, b = 255 }

   local s1, st1, add1 = _mk_self(PXZ)
   for i = 1, 66 do
      local e = add1('e' .. i, { v = false })
      s1._grid_entities[e] = true
      V142._enqueue(s1, e, RED)
   end
   k.one_handle = (st1.factory_creations == 1 and #s1._sperf_v142_pending == 66) and 1 or 0

   local s2, st2, add2 = _mk_self(PXZ)
   local va = { v = true }
   local ea = add2('A', va)
   s2._grid_entities[ea] = true
   V142._enqueue(s2, ea, RED)
   st2.handle.cb()
   local want = { 'A:flag=', 'A:can_query=false', 'A:visible=true', 'A:material=', 'A:widget=' }
   local order_ok = #st2.calls == 5
   for i, prefix in ipairs(want) do
      if order_ok and not tostring(st2.calls[i]):find(prefix:gsub('=', '='), 1, true) then
         order_ok = false
      end
   end
   k.setter_order = (order_ok and s2._grid_entities[ea] == false
      and #s2._sperf_v142_pending == 0 and st2.handle.destroys == 1) and 1 or 0

   local s3, st3, add3 = _mk_self(PXZ)
   local vb = { v = false }
   local eb = add3('B', vb)
   s3._grid_entities[eb] = true
   V142._enqueue(s3, eb, RED)
   st3.handle.cb(); st3.handle.cb(); st3.handle.cb()
   local held = (#s3._sperf_v142_pending == 1 and #st3.calls == 0)
   vb.v = true
   st3.handle.cb()
   k.invalid_wait = (held and #s3._sperf_v142_pending == 0 and #st3.calls == 5) and 1 or 0

   local s4, st4, add4 = _mk_self(PXZ)
   local vc, vd = { v = true }, { v = true }
   local ec = add4('C', vc)
   local ed = add4('D', vd)
   s4._grid_entities[ec] = true
   V142._enqueue(s4, ec, RED)
   s4._grid_entities[ed] = true
   V142._enqueue(s4, ed, BLUE)
   st4.handle.cb()
   local reds = tostring(st4.calls[5])
   local blues = tostring(st4.calls[10])
   k.colors = (reds:find('1.00,0.00,0.00', 1, true) and blues:find('0.00,0.00,1.00', 1, true)
      and st4.factory_creations == 1) and 1 or 0

   local s5, st5, add5 = _mk_self(PXZ)
   local ve = { v = true }
   local ee
   local ef = add5('F', { v = true })
   local trigger = _mk_re(st5, 'E', ve)
   local resE = { re = trigger }
   ee = { name = 'E' }
   local inner_get = s5._sperf_v142_get_re
   s5._sperf_v142_get_re = function(entity)
      if entity == ee then return trigger end
      return inner_get(entity)
   end
   -- Applying E adds F through the material setter's reentrant path.
   local base_model = trigger.get_model()
   local old_setm = base_model.set_material
   base_model.set_material = function(...)
      s5._grid_entities[ef] = true
      V142._enqueue(s5, ef, RED)
      return old_setm(...)
   end
   s5._grid_entities[ee] = true
   V142._enqueue(s5, ee, RED)
   st5.handle.cb()
   local waited = (#s5._sperf_v142_pending == 1)
   st5.handle.cb()
   k.reentrant = (waited and #s5._sperf_v142_pending == 0) and 1 or 0

   local s6, st6, add6 = _mk_self(PXZ)
   local vg = { v = true }
   local fault = { v = true }
   local eg = add6('G', vg, fault)   -- Inject a set_material fault.
   local eg2 = add6('G2', { v = true })
   s6._grid_entities[eg] = true
   V142._enqueue(s6, eg, RED)
   s6._grid_entities[eg2] = true
   V142._enqueue(s6, eg2, RED)
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local okF = pcall(function() st6.handle.cb() end)
   if V142._v766_on then
      -- V-766: the faulting entry stays for the next frame, the other one still renders; once the setter works the
      -- retry applies it and the queue empties
      local kept = (not okF) and #s6._sperf_v142_pending == 1 and s6._grid_entities[eg] == true and s6._grid_entities[eg2] == false
      fault.v = false
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local okR = pcall(function() st6.handle.cb() end)
      k.setter_fault = (kept and okR and #s6._sperf_v142_pending == 0 and s6._grid_entities[eg] == false
         and st6.handle.destroys == 1) and 1 or 0
   else
      -- R-142's first pump (the defect V-766 names): the faulting entry is dropped before its setters ran and the pass
      -- aborts, so G2 waits a frame; G is never retried and its grid flag stays true
      local legacy = (not okF) and #s6._sperf_v142_pending == 1 and s6._sperf_v142_pending[1].entity == eg2
         and s6._grid_entities[eg] == true
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function() st6.handle.cb() end)
      k.setter_fault = (legacy and #s6._sperf_v142_pending == 0 and s6._grid_entities[eg2] == false
         and s6._grid_entities[eg] == true) and 1 or 0
   end

   local s7, st7, add7 = _mk_self(PXZ)
   local eh = add7('H', { v = false })
   s7._grid_entities[eh] = true
   V142._enqueue(s7, eh, RED)
   local h7 = st7.handle
   PXZ._destroy_grid_entities(s7)
   local once = (h7.destroys == 1 and s7._sperf_v142_pending == nil
      and next(s7._grid_entities) == nil)
   PXZ._destroy_grid_entities(s7)
   k.cleanup_once = (once and h7.destroys == 1) and 1 or 0

   -- LEG 8: preserve registration order when several entries become valid.
   local s8, st8, add8 = _mk_self(PXZ)
   local vi, vj = { v = false }, { v = false }
   local ei = add8('I', vi)
   local ej = add8('J', vj)
   s8._grid_entities[ei] = true
   V142._enqueue(s8, ei, RED)
   s8._grid_entities[ej] = true
   V142._enqueue(s8, ej, RED)
   vi.v = true; vj.v = true
   st8.handle.cb()
   k.ordered = (tostring(st8.calls[1]):find('I:', 1, true)
      and tostring(st8.calls[6]):find('J:', 1, true) ~= nil) and 1 or 0

   local Point3 = _radiant.csg.Point3
   if not V142._v215_on then
      k.lazy_init = 0
      k.lazy_first_render = 0
      k.lazy_grow_delta = 0
      return
   end

   local function mk_lazy_self()
      local s, st = _mk_self(PXZ)
      s._max_size = 6
      s._border = 1
      s._rotation = 0
      s._rotate_entities = false
      s._color = { r = 10, g = 20, b = 30 }
      s._pattern = { { 'a', 'b' }, { 'b', 'a' } }
      s._grid = {}
      st.creations = {}
      s._get_pattern_entity = function(self2, x, y, max_size)
         if x < 1 or y < 1 or x > max_size or y > max_size then
            return false
         end
         local t = self2._pattern[1 + (x - 1) % #self2._pattern]
         t = t[1 + (y - 1) % #t]
         if t == 'a' then
            st.creations[#st.creations + 1] = x .. ',' .. y
            return { name = 'g' .. x .. ',' .. y, is_valid = function() return false end }
         end
         return false
      end
      s._hide_grid_entity_nodes = function() end
      return s, st
   end

   local saved_dep = { place = V142._dep.place, turn = V142._dep.turn }
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local okL, errL = pcall(function()
      local placed = {}
      V142._dep.place = function(entity, location) placed[#placed + 1] = entity.name end
      V142._dep.turn = function() end

      local s9, st9 = mk_lazy_self()
      PXZ._initialize_grid(s9)
      local rows = 0
      for _ in pairs(s9._grid) do rows = rows + 1 end
      k.lazy_init = (#st9.creations == 0 and rows == 4
         and next(s9._grid_entities) == nil) and 1 or 0

      local box = {
         min = Point3(0, 0, 0),
         max = Point3(4, 0, 4),
         get_size = function() return Point3(4, 0, 4) end,
      }
      PXZ._render_grid_entity_nodes(s9, box)
      local first_creates = #st9.creations
      local sentinels = 0
      for x, row in pairs(s9._grid) do
         for y, v in pairs(row) do
            if v == false then sentinels = sentinels + 1 end
         end
      end
      PXZ._render_grid_entity_nodes(s9, box)
      k.lazy_first_render = (first_creates == 2 and sentinels == 2
         and #st9.creations == first_creates and #placed >= 2) and 1 or 0

      local before_grow = #st9.creations
      local bigbox = {
         min = Point3(0, 0, 0),
         max = Point3(6, 0, 6),
         get_size = function() return Point3(6, 0, 6) end,
      }
      PXZ._render_grid_entity_nodes(s9, bigbox)
      local grow_creates = #st9.creations - before_grow
      PXZ._render_grid_entity_nodes(s9, bigbox)
      k.lazy_grow_delta = (grow_creates == 6 and #st9.creations == before_grow + 6) and 1 or 0
   end)
   V142._dep.place = saved_dep.place
   V142._dep.turn = saved_dep.turn
   if not okL then error(errL) end
end

function V142.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v142'))
   if radiant.util.get_config('v142_fix', true) ~= true then
      log:always('PATCH v142_fix SKIPPED (kill switch mods.aoc.v142_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v142_fix %s%s',
      ok and 'INSTALLED (one shared PatternXZ frame handle)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   V142._v766_on = radiant.util.get_config('v766_fix', true) == true
   if V142._v766_on then
      log:always('PATCH v766_fix INSTALLED (ordered single-pass preview pump; an entry leaves only after its setters succeeded)')
   else
      log:always('PATCH v766_fix SKIPPED (kill switch v766_fix=false)')
   end

   if radiant.util.get_config('v142_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v142_nonce', 'none'))
      radiant.set_realtime_timer('v142 cell start', 25000, function()
         local k = { one_handle = -1, setter_order = -1, invalid_wait = -1,
                     colors = -1, reentrant = -1, setter_fault = -1,
                     cleanup_once = -1, ordered = -1,
                     lazy_init = -1, lazy_first_render = -1, lazy_grow_delta = -1,
                     err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V142CELL korfel: %s', tostring(errc))
         end
         log:always('V142CELL RESULT nonce=%s schema=3 v766=' .. (V142._v766_on and '1' or '0') .. ' one_handle=%d setter_order=%d invalid_wait=%d colors=%d reentrant=%d setter_fault=%d cleanup_once=%d ordered=%d lazy_init=%d lazy_first_render=%d lazy_grow_delta=%d err=%d',
            nonce, k.one_handle, k.setter_order, k.invalid_wait, k.colors,
            k.reentrant, k.setter_fault, k.cleanup_once, k.ordered,
            k.lazy_init, k.lazy_first_render, k.lazy_grow_delta, k.err)
      end)
   end
end

return V142
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7ef3cfd6
