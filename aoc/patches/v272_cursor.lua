
local V272 = {}

local _installed = false
local _c = { cursor_skips = 0, target_skips = 0 }
V272.counters = _c

local Color4 = _radiant.csg.Color4
local Cube3 = _radiant.csg.Cube3
local Point3 = _radiant.csg.Point3
local Region3 = _radiant.csg.Region3

local function _selector_guard(fn)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src)
   assert(src:find('xz_region_selector', 1, true), 'fel källfil: ' .. src)
   local is_ace_file = src:find('stonehearth_ace', 1, true) ~= nil
   local ok = (is_ace_file and d.linedefined == 826 and d.lastlinedefined == 841)
      or (not is_ace_file and d.linedefined == 770 and d.lastlinedefined == 785)
   assert(ok, '_update_cursor moved/wrapped: ' .. src
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _guard(fn, from, to, name)
   local d = debug.getinfo(fn, 'S')
   assert(d.linedefined == from and d.lastlinedefined == to
      and d.short_src:find(name, 1, true),
      name .. ' moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _mk_update_cursor()
   return function(self, box, stabbed_normal)
      local cursor = self._cursor_fn and self._cursor_fn(box, stabbed_normal)

      if cursor == self._current_cursor then
         _c.cursor_skips = _c.cursor_skips + 1
         return
      end

      if self._cursor_obj then
         self._cursor_obj:destroy()
         self._cursor_obj = nil
      end

      if cursor then
         self._cursor_obj = _radiant.client.set_cursor(cursor)
      end
      self._current_cursor = cursor
   end
end

local function _install_vanilla()
   local XZ = radiant.mods.require('stonehearth.services.client.selection.xz_region_selector')
   assert(type(XZ) == 'table', 'vanilla XZRegionSelector saknas')
   _selector_guard(XZ._update_cursor)
   V272._stock_vanilla = XZ._update_cursor
   XZ._update_cursor = _mk_update_cursor()
   V272._vanilla_cls = XZ
end

local function _install_ace()
   assert(rawget(_G, 'stonehearth_ace') ~= nil, 'ACE absent')
   local XZ = radiant.mods.require('stonehearth_ace.services.client.selection.xz_region_selector')
   assert(type(XZ) == 'table', 'ACE XZRegionSelector saknas')
   if rawequal(XZ, V272._vanilla_cls) then
      V272._ace_shared = true
      return
   end
   _selector_guard(XZ._update_cursor)
   V272._stock_ace = XZ._update_cursor
   XZ._update_cursor = _mk_update_cursor()
   V272._ace_cls = XZ
end

local function _install_delete()
   local DE = radiant.mods.require('stonehearth.services.client.build_editor.delete_structure_editor')
   assert(type(DE) == 'table', 'DeleteStructureEditor saknas')
   _guard(DE._switch_to_target, 67, 86, 'delete_structure_editor')
   V272._stock_delete = DE._switch_to_target

   DE._switch_to_target = function(self, entity)
      -- empty ground: stock never sets _current_target, so nil ~= nil does nothing there; the remembered target must not
      -- send nil to the location getter (G-1333: check.lua:39 asserted twice). The last indicator stays, as in stock.
      if entity == nil then return end
      if entity ~= self._current_target then
         local color = Color4(255, 0, 0, 128)
         local model = Region3(Cube3(Point3(-1, -1, -1), Point3(1, 1, 1)))

         local location = radiant.entities.get_world_grid_location(entity)
         model:translate(location)

         if self._indicator then
            self._indicator:destroy()
            self._indicator = nil
         end
         self._indicator = _radiant.client.create_region_outline_node(RenderRootNode,
                                                                      model,
                                                                      color,
                                                                      color,
                                                                      'materials/transparent.material.json',
                                                                      1)
         self._current_target = entity
      else
         _c.target_skips = _c.target_skips + 1
      end
   end
   V272._delete_cls = DE
end

-- ==== Cell ================================================================
local function _run_cell(k)
   if V272._vanilla_cls and V272._stock_vanilla then
      local XZ = V272._vanilla_cls
      local cur = 'stonehearth:cursors:arrow'
      local function mk(name)
         return setmetatable({ _cursor_fn = function() return name end },
            { __index = XZ })
      end
      local fP = mk(cur)
      fP:_update_cursor(nil, nil)
      local obj1 = fP._cursor_obj
      local skips0 = _c.cursor_skips
      fP:_update_cursor(nil, nil)
      local fix_ok = rawequal(fP._cursor_obj, obj1)
         and _c.cursor_skips == skips0 + 1
         and fP._current_cursor == cur

      local fS = mk(cur)
      fS._update_cursor = V272._stock_vanilla
      fS:_update_cursor(nil, nil)
      local objS1 = fS._cursor_obj
      fS:_update_cursor(nil, nil)
      local stock_churns = (not rawequal(fS._cursor_obj, objS1))
         and fS._current_cursor == nil
      k.cursor_skip = (fix_ok and stock_churns) and 1 or 0

      fP._cursor_fn = function() return 'stonehearth:cursors:attack_cursor' end
      fP:_update_cursor(nil, nil)
      local switched = fP._cursor_obj ~= nil and not rawequal(fP._cursor_obj, obj1)
         and fP._current_cursor == 'stonehearth:cursors:attack_cursor'
      fP._cursor_fn = nil
      fP:_update_cursor(nil, nil)
      local cleared = fP._cursor_obj == nil and fP._current_cursor == nil
      local skips2 = _c.cursor_skips
      fP:_update_cursor(nil, nil)   -- nil == nil => skip
      k.cursor_switch = (switched and cleared
         and _c.cursor_skips == skips2 + 1) and 1 or 0

      if fS._cursor_obj then
         fS._cursor_obj:destroy()
      end

      local fD = mk(cur)
      fD:_update_cursor(nil, nil)
      local objD = fD._cursor_obj
      fD._update_cursor = function() end   -- defekt: no-op
      fD._cursor_fn = function() return 'stonehearth:cursors:attack_cursor' end
      fD:_update_cursor(nil, nil)
      local defect_switched = fD._cursor_obj ~= nil
         and not rawequal(fD._cursor_obj, objD)
         and fD._current_cursor == 'stonehearth:cursors:attack_cursor'
      k.control_seen = (not defect_switched) and 1 or 0
      if fD._cursor_obj then
         fD._cursor_obj:destroy()
      end
   end

   if V272._ace_shared then
      local ace_path = radiant.mods.require('stonehearth_ace.services.client.selection.xz_region_selector')
      k.ace_skip = rawequal(ace_path, V272._vanilla_cls) and 1 or 0
   elseif V272._ace_cls then
      local XZ = V272._ace_cls
      local f = setmetatable({ _cursor_fn = function() return 'stonehearth:cursors:arrow' end },
         { __index = XZ })
      f:_update_cursor(nil, nil)
      local obj1 = f._cursor_obj
      local skips0 = _c.cursor_skips
      f:_update_cursor(nil, nil)
      k.ace_skip = (rawequal(f._cursor_obj, obj1)
         and _c.cursor_skips == skips0 + 1) and 1 or 0
      f._cursor_fn = nil
      f:_update_cursor(nil, nil)
   end

   if V272._delete_cls and V272._stock_delete then
      local DE = V272._delete_cls
      local saved_loc = radiant.entities.get_world_grid_location
      local ok4, err4 = pcall(function()
         radiant.entities.get_world_grid_location = function() return Point3(0, 0, 0) end
         local e1 = { id = 1 }
         local e2 = { id = 2 }
         local fP = setmetatable({}, { __index = DE })
         fP:_switch_to_target(e1)
         local node1 = fP._indicator
         local tskips0 = _c.target_skips
         fP:_switch_to_target(e1)
         local fix_ok = rawequal(fP._indicator, node1)
            and _c.target_skips == tskips0 + 1
            and fP._current_target == e1
         fP:_switch_to_target(e2)
         local switched = fP._indicator ~= nil and not rawequal(fP._indicator, node1)
            and fP._current_target == e2

         local fS = setmetatable({}, { __index = DE })
         fS._switch_to_target = V272._stock_delete
         fS:_switch_to_target(e1)
         local nS1 = fS._indicator
         fS:_switch_to_target(e1)
         local stock_churns = not rawequal(fS._indicator, nS1)
            and fS._current_target == nil
         k.delete_skip = (fix_ok and switched and stock_churns) and 1 or 0
         if fP._indicator then fP._indicator:destroy() end
         if fS._indicator then fS._indicator:destroy() end
      end)
      radiant.entities.get_world_grid_location = saved_loc
      if not ok4 then
         error(err4, 0)
      end
   end
end

function V272.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v272'))

   if radiant.util.get_config('v272_fix', true) == true then
      local okv, errv = pcall(_install_vanilla)
      local oka, erra = pcall(_install_ace)
      local okd, errd = pcall(_install_delete)
      local n = (okv and 1 or 0) + (oka and 1 or 0) + (okd and 1 or 0)
      log:always('PATCH v272_fix %s (bodies %d/3: vanilla=%s ace=%s delete=%s)%s',
         n > 0 and 'INSTALLED' or 'SKIPPED', n,
         okv and 'ok' or 'skip',
         oka and (V272._ace_shared and 'ok(delad klass)' or 'ok') or 'skip',
         okd and 'ok' or 'skip',
         n == 3 and '' or (' err=' .. tostring(errv or true) .. '/' .. tostring(erra or true) .. '/' .. tostring(errd or true)))
   else
      log:always('PATCH v272_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v272_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v272_nonce', 'none'))
      radiant.set_realtime_timer('v272 cell start', 25000, function()
         local k = { cursor_skip = -1, cursor_switch = -1, ace_skip = -1,
                     delete_skip = -1, control_seen = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V272CELL korfel: %s', tostring(errc))
         end
         log:always('V272CELL RESULT nonce=%s schema=2 cursor_skip=%d cursor_switch=%d ace_skip=%d delete_skip=%d control_seen=%d err=%d',
            nonce, k.cursor_skip, k.cursor_switch, k.ace_skip, k.delete_skip, k.control_seen, k.err)
      end)
   end
end

return V272
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 696ffbc7
