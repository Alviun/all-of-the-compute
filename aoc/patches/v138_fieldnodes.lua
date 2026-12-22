
local V138 = {}

local RF = require 'lib.runtime_fault'
local _installed = false

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v138_fieldnodes'), require('lib.ace_version').why('v138_fieldnodes'))

   local ZR = radiant.mods.require('stonehearth.renderers.zone_renderer')
   assert(type(ZR) == 'table', 'ZoneRenderer saknas')
   assert(rawget(ZR, '_sperf_v138') == nil, 'already patched')
   local dsn = debug.getinfo(ZR.set_render_nodes, 'S')
   assert(dsn.short_src:find('zone_renderer', 1, true)
      and dsn.linedefined == 149 and dsn.lastlinedefined == 153,
      'set_render_nodes moved/wrapped: ' .. tostring(dsn.short_src)
      .. '@' .. tostring(dsn.linedefined) .. '-' .. tostring(dsn.lastlinedefined))
   local dup = debug.getinfo(ZR._update_render_nodes, 'S')
   assert(dup.short_src:find('zone_renderer', 1, true)
      and dup.linedefined == 193 and dup.lastlinedefined == 199,
      '_update_render_nodes moved/wrapped: ' .. tostring(dup.linedefined))
   assert(type(ZR._show_hud_view) == 'function', '_show_hud_view saknas')

   local FF = radiant.mods.require('stonehearth.renderers.farmer_field.farmer_field_renderer')
   assert(type(FF) == 'table', 'FarmerFieldRenderer saknas')
   assert(rawget(FF, '_sperf_v138') == nil, 'field renderer already patched')
   local dfu = debug.getinfo(FF._update, 'S')
   assert(dfu.short_src:find('ace_farmer_field_renderer', 1, true)
      and dfu.linedefined == 51 and dfu.lastlinedefined == 75,
      '_update moved/wrapped: ' .. tostring(dfu.short_src)
      .. '@' .. tostring(dfu.linedefined))
   local dda = debug.getinfo(FF._update_and_get_dirt_node_array, 'S')
   assert(dda.short_src:find('ace_farmer_field_renderer', 1, true)
      and dda.linedefined == 200, 'dirt-helpern moved: ' .. tostring(dda.linedefined))
   local dfa = debug.getinfo(FF._update_and_get_fertilized_node_array, 'S')
   assert(dfa.short_src:find('ace_farmer_field_renderer', 1, true)
      and dfa.linedefined == 228, 'fertilizer-helpern moved: ' .. tostring(dfa.linedefined))
   local dfi = debug.getinfo(FF.initialize, 'S')
   assert(dfi.short_src:find('ace_farmer_field_renderer', 1, true)
      and dfi.linedefined == 15, 'initialize moved: ' .. tostring(dfi.linedefined))

   ZR._sperf_v138 = true
   FF._sperf_v138 = true

   local old_init = FF.initialize
   FF.initialize = function(self, ...)
      local rets = { old_init(self, ...) }
      if self._zone_renderer then
         self._zone_renderer._sperf_v138_mark = true
      end
      if self._fertilized_zone_renderer then
         self._fertilized_zone_renderer._sperf_v138_mark = true
      end
      return unpack(rets)
   end

   local old_set = ZR.set_render_nodes
   ZR.set_render_nodes = function(self, render_nodes)
      if not self._sperf_v138_mark then
         return old_set(self, render_nodes)   -- Unmarked renderers use stock behavior.
      end
      local matkey = self:_show_hud_view() and true or false
      local prev = self._sperf_v138_snap
      local can_skip = false
      if prev and prev.matkey == matkey
            and type(render_nodes) == 'table'
            and getmetatable(render_nodes) == nil then
         local n = 0
         local same = true
         for i, node in ipairs(render_nodes) do
            n = i
            if not rawequal(node, prev.list[i]) then
               same = false
               break
            end
         end
         if same and n == prev.len and n > 0 and n == #render_nodes then
            can_skip = true
         end
      end
      self._render_nodes = render_nodes
      if can_skip then
         return self
      end
      self._sperf_v138_snap = nil
      self:_update_render_nodes()
      if type(render_nodes) == 'table' and getmetatable(render_nodes) == nil then
         local snap = { list = {}, len = 0, matkey = matkey }
         local ok, snapErr = pcall(function()
            for i, node in ipairs(render_nodes) do
               snap.list[i] = node
               snap.len = i
            end
         end)
         if ok and snap.len > 0 and snap.len == #render_nodes then
            self._sperf_v138_snap = snap
         elseif not ok then
            RF.once('v138.snapshot', snapErr)
         end
      end
      return self
   end

   -- V-1069: an empty item map against an empty item map needs no diff on a field-owned renderer
   local dsc = debug.getinfo(ZR.set_current_items, 'S')
   local dus = debug.getinfo(ZR._update_item_states, 'S')
   if dsc.short_src:find('zone_renderer', 1, true) and not dsc.short_src:find('ace_', 1, true)
         and dsc.linedefined == 117 and dsc.lastlinedefined == 147
         and dus.short_src:find('zone_renderer', 1, true) and not dus.short_src:find('ace_', 1, true)
         and dus.linedefined == 166 and dus.lastlinedefined == 175 then
      local old_items = ZR.set_current_items
      local stock_states = ZR._update_item_states
      ZR.set_current_items = function(self, current_items)
         if self._sperf_v138_mark and self._update_item_states == stock_states then
            local held = self._items
            if type(held) == 'table' and getmetatable(held) == nil and next(held) == nil
                  and type(current_items) == 'table' and getmetatable(current_items) == nil and next(current_items) == nil then
               self:_show_hud_view()
               return self
            end
         end
         return old_items(self, current_items)
      end
   end

   local ddname = type(rawget(ZR, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local old_zdestroy = ZR[ddname]
   ZR[ddname] = function(self, ...)
      self._sperf_v138_snap = nil
      return old_zdestroy(self, ...)
   end
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local ZR = radiant.mods.require('stonehearth.renderers.zone_renderer')
   assert(rawget(ZR, '_sperf_v138') == true, 'v138_fix ej installerad')

   local function mk(marked, hud)
      local st = { sets = 0, vis = 0, calls = {} }
      local s = setmetatable({
         _sperf_v138_mark = marked or nil,
         _show_hud_view = function() return hud and true or false end,
      }, { __index = ZR })
      local function node(name)
         return {
            set_material = function(_, m)
               if st.fault then error('v138 injected setter fault') end
               st.sets = st.sets + 1
               st.calls[#st.calls + 1] = name .. ':' .. tostring(m)
            end,
            set_visible = function() st.vis = st.vis + 1 end,
         }
      end
      return s, st, node
   end

   local s1, st1, node1 = mk(false, false)
   local a1 = { node1('a'), node1('b') }
   ZR.set_render_nodes(s1, a1)
   ZR.set_render_nodes(s1, a1)
   k.unmarked_stock = (st1.sets == 4) and 1 or 0

   local s2, st2, node2 = mk(true, false)
   local nA, nB = node2('a'), node2('b')
   ZR.set_render_nodes(s2, { nA, nB })
   local after_first = st2.sets
   local fresh = { nA, nB }
   ZR.set_render_nodes(s2, fresh)
   k.identical_skip = (after_first == 2 and st2.sets == 2
      and rawequal(s2._render_nodes, fresh)) and 1 or 0

   -- LEG 3: reordering uses stock behavior.
   ZR.set_render_nodes(s2, { nB, nA })
   k.reorder_stock = (st2.sets == 4) and 1 or 0

   -- LEG 4: length changes use stock behavior.
   local nC = node2('c')
   ZR.set_render_nodes(s2, { nB, nA, nC })
   local l4a = st2.sets == 7
   ZR.set_render_nodes(s2, { nB, nA })
   k.len_change_stock = (l4a and st2.sets == 9) and 1 or 0

   local nD = node2('d')
   ZR.set_render_nodes(s2, { nB, nD })
   k.replace_stock = (st2.sets == 11) and 1 or 0

   ZR.set_render_nodes(s2, {})
   ZR.set_render_nodes(s2, { nB, nD })
   k.empty_stock = (st2.sets == 13) and 1 or 0

   -- LEG 7: material-key changes use stock behavior.
   local s7, st7, node7 = mk(true, false)
   local hud = false
   s7._show_hud_view = function() return hud end
   local n1, n2 = node7('a'), node7('b')
   ZR.set_render_nodes(s7, { n1, n2 })
   hud = true
   ZR.set_render_nodes(s7, { n1, n2 })
   k.matkey_stock = (st7.sets == 4
      and tostring(st7.calls[3]):find('ghost_item', 1, true) ~= nil) and 1 or 0

   local s8, st8, node8 = mk(true, false)
   local meta = setmetatable({ node8('a') }, {})
   ZR.set_render_nodes(s8, meta)
   ZR.set_render_nodes(s8, meta)
   k.metatable_stock = (st8.sets == 2) and 1 or 0

   local s9, st9, node9 = mk(true, false)
   local nx = node9('x')
   st9.fault = true
   local ok9 = pcall(function() ZR.set_render_nodes(s9, { nx }) end)
   st9.fault = nil
   ZR.set_render_nodes(s9, { nx })
   k.setter_fault = ((not ok9) and s9._sperf_v138_snap ~= nil and st9.sets == 1) and 1 or 0

   local ddname = type(rawget(ZR, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local s10, st10, node10 = mk(true, false)
   ZR.set_render_nodes(s10, { node10('a') })
   local had = s10._sperf_v138_snap ~= nil
   pcall(function() ZR[ddname](s10) end)
   k.destroy_clear = (had and s10._sperf_v138_snap == nil) and 1 or 0
end

function V138.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v138'))
   if radiant.util.get_config('v138_fix', true) ~= true then
      log:always('PATCH v138_fix SKIPPED (kill switch)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v138_fix %s%s',
      ok and 'INSTALLED (identical field node lists skip native setters)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if radiant.util.get_config('v138_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v138_nonce', 'none'))
      radiant.set_realtime_timer('v138 cell start', 25000, function()
         local k = { unmarked_stock = -1, identical_skip = -1, reorder_stock = -1,
                     len_change_stock = -1, replace_stock = -1, empty_stock = -1,
                     matkey_stock = -1, metatable_stock = -1, setter_fault = -1,
                     destroy_clear = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V138CELL korfel: %s', tostring(errc))
         end
         log:always('V138CELL RESULT nonce=%s schema=1 unmarked_stock=%d identical_skip=%d reorder_stock=%d len_change_stock=%d replace_stock=%d empty_stock=%d matkey_stock=%d metatable_stock=%d setter_fault=%d destroy_clear=%d err=%d',
            nonce, k.unmarked_stock, k.identical_skip, k.reorder_stock,
            k.len_change_stock, k.replace_stock, k.empty_stock, k.matkey_stock,
            k.metatable_stock, k.setter_fault, k.destroy_clear, k.err)
      end)
   end
end

return V138
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 601aa2c6
