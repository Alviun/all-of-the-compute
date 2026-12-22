
local V125 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
V125.counters = { v827_rebuilds = 0 }

local function _assert_ace()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v125_mining'), require('lib.ace_version').why('v125_mining'))
end

local function _focus_key(self)
   local ladders_region = self:get_ladders_region()
   if ladders_region and not ladders_region:empty() then
      return 'L'
   end
   local owner = tostring(self._entity:get_player_id())
   local town = stonehearth.town:get_town(self._entity:get_player_id())
   local town_entity = town and (town:get_hearth() or town:get_banner())
   local loc = town_entity and town_entity:is_valid()
      and radiant.entities.get_world_grid_location(town_entity)
   if loc then
      return 'N:' .. owner .. ':' .. loc.x .. ',' .. loc.y .. ',' .. loc.z
   end
   return 'N:' .. owner .. ':none'
end
V125._focus_key_for_cell = _focus_key

local function _install()
   _assert_ace()
   local MZ = radiant.mods.require('stonehearth.components.mining_zone.mining_zone_component')
   assert(type(MZ) == 'table', 'MiningZoneComponent saknas')
   assert(rawget(MZ, '_sperf_v125') == nil, 'already patched')
   local da = debug.getinfo(MZ._add_unsupported_blocks, 'S')
   assert(da.short_src:find('ace_mining_zone_component', 1, true)
      and da.linedefined == 888 and da.lastlinedefined == 896,
      '_add_unsupported_blocks moved/wrapped: ' .. tostring(da.short_src)
      .. '@' .. tostring(da.linedefined) .. '-' .. tostring(da.lastlinedefined))
   local dg = debug.getinfo(MZ.get_next_unsupported_bucket, 'S')
   assert(dg.short_src:find('ace_mining_zone_component', 1, true) and dg.linedefined == 113,
      'get_next_unsupported_bucket moved/wrapped: ' .. tostring(dg.linedefined))
   local dr = debug.getinfo(MZ._on_region_changed, 'S')
   assert(dr.short_src:find('v100_wins', 1, true),
      '_on_region_changed ar inte t2a-replikan: ' .. tostring(dr.short_src))
   local dl = require('lib.quiet_log').wrap(radiant.log.create_logger('mining'))
   MZ._sperf_v125 = true

   MZ._add_unsupported_blocks = function(self, destination_region, unsupported_region)
      if not unsupported_region:empty() then
         local force = true
         local okKey, key = pcall(_focus_key, self)
         if not okKey then
            RF.once('v125.focus_key', key)
         end
         if okKey and self._sperf_v125_key ~= nil
               and self._sv._unsupported_buckets
               and key == self._sperf_v125_key then
            force = false
         end
         -- V-827: a block mining left unsupported since the last pick (marks left by the mine_point wrapper below)
         local above, dirty = self._sperf_v827_above, self._sperf_v827_dirty
         if above ~= nil or dirty then
            self._sperf_v827_above, self._sperf_v827_dirty = nil, nil
            if not force and (dirty or unsupported_region:contains(above)) then
               force = true
               V125.counters.v827_rebuilds = V125.counters.v827_rebuilds + 1
            end
         end
         local unsupported_bucket_region, distance = self:get_next_unsupported_bucket(force)
         if okKey then
            self._sperf_v125_key = key
         else
            self._sperf_v125_key = nil
         end
         if unsupported_bucket_region then
            dl:debug('adding first bucket of unsupported blocks to destination')
            destination_region:add_region(unsupported_bucket_region)
         end
      end
   end

   -- V-827 (v827_fix, default on): ACE's mine_point (:356-373) adds the block above a mined point to the unsupported
   -- region (:369) without dropping the cached buckets, and a reused bucket list never holds that block. The block was
   -- standing on the mined point, so the unsupported region (:74-104: terrain with no terrain below within reach) can
   -- only hold it now if :369 just added it. The next bucket pick then rebuilds the buckets, as ACE itself always does:
   -- the pick inside mine_point's own destination update (:373) sees the pending point, and when that update finds
   -- other blocks first (the pick is only a fallback, :612-614) the zone stays marked until its next pick.
   V125.v827 = radiant.util.get_config('v827_fix', true) ~= false
   if V125.v827 then
      local dm = debug.getinfo(MZ.mine_point, 'S')
      assert(dm.short_src:find('ace_mining_zone_component', 1, true) and dm.linedefined == 324 and dm.lastlinedefined == 384,
         'mine_point moved/wrapped: ' .. tostring(dm.short_src) .. '@' .. tostring(dm.linedefined) .. '-' .. tostring(dm.lastlinedefined))
      local unit_y = _radiant.csg.Point3.unit_y
      local function _above(self, point)
         return point + unit_y - radiant.entities.get_world_grid_location(self._entity)
      end
      local function _settle(self, above)
         if self._sperf_v827_above ~= nil and self:get_unsupported():contains(above) then
            self._sperf_v827_dirty = true
         end
         self._sperf_v827_above = nil
      end
      local old_mine = MZ.mine_point
      -- every result of the original is passed on: since ACE 0.9.6.22 mine_point returns the loot AND the spawns
      -- (:384), and a wrapper that kept only the first would take the mined enemies out of the game
      local function finish(self, okA, above, ...)
         if okA then
            local okS, serr = pcall(_settle, self, above)
            if not okS then
               self._sperf_v827_above = nil
               RF.once('v827.settle', serr)
            end
         end
         return ...
      end
      MZ.mine_point = function(self, point, ...)
         local okA, above = pcall(_above, self, point)
         if not okA then
            RF.once('v827.above', above)
         end
         self._sperf_v827_above = okA and above or nil
         return finish(self, okA, above, old_mine(self, point, ...))
      end
      -- later wrappers (V-1402) recognise this one and check the body underneath it
      rawset(MZ, '_aoc_v827_wrapper', MZ.mine_point)
      rawset(MZ, '_aoc_v827_inner', old_mine)
   end
end

-- ==== Exact-body-cell =====================================================
local function _run_cell(k)
   local MZ = radiant.mods.require('stonehearth.components.mining_zone.mining_zone_component')
   assert(rawget(MZ, '_sperf_v125') == true, 'v125_fix ej installerad')
   local Region3 = _radiant.csg.Region3
   local Cube3 = _radiant.csg.Cube3
   local Point3 = _radiant.csg.Point3

   local function mk_zone(pid)
      local z
      z = setmetatable({
         _entity = { get_player_id = function() return pid end },
         _sv = { _unsupported_buckets = nil },
         _forces = {},
         _bucket = nil,
         _ladders = nil,
         get_ladders_region = function(self) return self._ladders end,
         get_next_unsupported_bucket = function(self, force)
            table.insert(self._forces, force and true or false)
            self._sv._unsupported_buckets = { true }
            return self._bucket, 1
         end,
      }, { __index = MZ })
      return z
   end
   local uns = Region3()
   uns:add_cube(Cube3(Point3(0, 0, 0), Point3(2, 1, 2)))
   local empty = Region3()

   local z1 = mk_zone('sperf_v125_nobody')
   local dest = Region3()
   MZ._add_unsupported_blocks(z1, dest, empty)
   k.empty_skip = (#z1._forces == 0 and z1._sperf_v125_key == nil) and 1 or 0

   MZ._add_unsupported_blocks(z1, dest, uns)
   k.first_force = (#z1._forces == 1 and z1._forces[1] == true
      and z1._sperf_v125_key == 'N:sperf_v125_nobody:none') and 1 or 0

   MZ._add_unsupported_blocks(z1, dest, uns)
   k.same_focus = (#z1._forces == 2 and z1._forces[2] == false) and 1 or 0

   -- LEG 4: a retired or invalidated cache forces an update.
   z1._sv._unsupported_buckets = nil
   MZ._add_unsupported_blocks(z1, dest, uns)
   k.cache_gone = (z1._forces[3] == true) and 1 or 0

   -- LEG 5: changing step mode changes the key and forces stock behavior.
   local lad = Region3()
   lad:add_cube(Cube3(Point3(0, 0, 0), Point3(1, 4, 1)))
   z1._ladders = lad
   MZ._add_unsupported_blocks(z1, dest, uns)
   local l5a = (z1._forces[4] == true and z1._sperf_v125_key == 'L')
   MZ._add_unsupported_blocks(z1, dest, uns)
   local l5b = (z1._forces[5] == false)
   z1._ladders = nil
   MZ._add_unsupported_blocks(z1, dest, uns)
   k.mode_switch = (l5a and l5b and z1._forces[6] == true) and 1 or 0

   -- LEG 6: a different owner or focus produces a separate key.
   local z2 = mk_zone('player_1')   -- A real town uses its hearth or banner location key.
   MZ._add_unsupported_blocks(z2, dest, uns)
   local diff = (z2._forces[1] == true and z2._sperf_v125_key ~= z1._sperf_v125_key)
   MZ._add_unsupported_blocks(z2, dest, uns)
   k.owner_focus = (diff and z2._forces[2] == false) and 1 or 0

   -- LEG 7: a focus-read error forces stock behavior and clears the key.
   local z3 = mk_zone('sperf_v125_nobody')
   MZ._add_unsupported_blocks(z3, dest, uns)   -- Publish the key.
   z3.get_ladders_region = function() error('v125 injected') end
   MZ._add_unsupported_blocks(z3, dest, uns)
   k.key_fault = (z3._forces[2] == true and z3._sperf_v125_key == nil) and 1 or 0

   local z4 = mk_zone('sperf_v125_nobody')
   local bucket = Region3()
   bucket:add_cube(Cube3(Point3(5, 0, 5), Point3(6, 1, 6)))
   z4._bucket = bucket
   local d4 = Region3()
   MZ._add_unsupported_blocks(z4, d4, uns)
   k.bucket_added = (d4:get_area() == bucket:get_area()) and 1 or 0
end

function V125.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v125'))
   if radiant.util.get_config('v125_fix', true) ~= true then
      log:always('PATCH v125_fix SKIPPED (kill switch mods.aoc.v125_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v125_fix %s%s',
      ok and 'INSTALLED (transient focus-key gates bucket recalcs)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   if V125.v827 then
      log:always('PATCH v827_fix INSTALLED (a block left unsupported by mining beneath it rebuilds the unsupported buckets)')
   else
      log:always('PATCH v827_fix SKIPPED (kill switch mods.aoc.v827_fix=false)')
   end

   if radiant.util.get_config('v125_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v125_nonce', 'none'))
      radiant.set_realtime_timer('v125 cell start', 25000, function()
         local k = { empty_skip = -1, first_force = -1, same_focus = -1,
                     cache_gone = -1, mode_switch = -1, owner_focus = -1,
                     key_fault = -1, bucket_added = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V125CELL korfel: %s', tostring(errc))
         end
         log:always('V125CELL RESULT nonce=%s schema=1 empty_skip=%d first_force=%d same_focus=%d cache_gone=%d mode_switch=%d owner_focus=%d key_fault=%d bucket_added=%d err=%d',
            nonce, k.empty_skip, k.first_force, k.same_focus, k.cache_gone,
            k.mode_switch, k.owner_focus, k.key_fault, k.bucket_added, k.err)
      end)
   end
end

return V125
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 600af7d8
