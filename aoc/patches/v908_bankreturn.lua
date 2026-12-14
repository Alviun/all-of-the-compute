--[[
   V-908 (gate v908_fix, default on; kill switch mods.aoc.v908_fix=false; SP/MP via lib.mp_gate). Alviun 2026-11-03,
   alternative (a): the surplus goes back as items at the building when the plan is done.
   ACE's building bank (ace_building.lua:180-224) books every stack of a delivered item against its material's remaining
   cost, and the drop-off destroys the item; when the plan completes ACE clears the bank (:347-359), so stacks delivered
   beyond the cost are lost (a wheat bale of 120 stacks for a roof that needs 72 loses 48).
   Fix: every banked delivery is recorded per material (item uri, stacks, quality) in the building's saved data
   (_sv._aoc_v908, plain data a game without AOC ignores). At plan completion, before ACE clears the bank, a material whose
   banked count is still positive gets that many stacks back as items of the delivered uris (latest delivery first, each
   item at most its uri's stack size and the stacks that delivery brought), owned by the building's player and put on
   the ground next to the town's banner, where the game also puts a finished building's leftover resources and haulers
   take them as any dropped item (V-1412: until 0.98.5 they went to the building entity's own place, the world origin).
   The build itself is unchanged.
]]

local MPGate = require 'lib.mp_gate'
local RF = require 'lib.runtime_fault'

local V908 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v908'))
local _installed = false
local _c = { recorded = 0, completions = 0, returned_items = 0, returned_stacks = 0, faults = 0, mp = 0, delivered = 0 }
V908.counters = _c
V908.MAX_RECORDS = 64   -- per material; equal uri + quality deliveries are merged first
V908.PINS = { try_bank_resource = { 180, 224 }, _on_plan_complete = { 347, 359 } }

local function _record(self, item, material)
   if radiant.util.is_number(material) then
      material = self._registered_materials_by_entity[material]
   end
   if not material then return end
   local sc = item:get_component('stonehearth:stacks')
   local stacks = sc and sc:get_stacks() or 1
   local quality = radiant.entities.get_item_quality(item)
   local uri = item:get_uri()
   local all = self._sv._aoc_v908 or {}
   self._sv._aoc_v908 = all
   local list = all[material] or {}
   all[material] = list
   local last = list[#list]
   if last and last.uri == uri and last.quality == quality then
      last.stacks = last.stacks + stacks
   elseif #list < V908.MAX_RECORDS then
      list[#list + 1] = { uri = uri, stacks = stacks, quality = quality }
   else
      list[#list].stacks = list[#list].stacks + stacks   -- bounded: the oldest kinds keep their own records
   end
   _c.recorded = _c.recorded + 1
end
V908._record = _record

-- the items the surplus of one material comes back as: latest delivery first
function V908.plan_returns(list, surplus)
   local out = {}
   for i = #list, 1, -1 do
      if surplus <= 0 then break end
      local d = list[i]
      local take = math.min(surplus, d.stacks)
      if take > 0 then
         out[#out + 1] = { uri = d.uri, stacks = take, quality = d.quality }
         surplus = surplus - take
      end
   end
   return out
end

-- Where the surplus goes (V-1412): next to the town's banner, as the game's own completion job puts a finished
-- building's leftover resources (building_completion_job.lua:201-239: the landing location, 1-5 blocks). The building
-- entity itself is no place to drop at: the building service puts every Build2 building entity at the world origin
-- (building_service.lua:269), so items dropped "at the building" landed far from the town (a player report,
-- 2026-11-27). Without a town location: the middle of the building's own bounds, on the ground.
function V908._drop_origin(self)
   local origin, radius
   pcall(function()
      local town = stonehearth.town:get_town(self._entity:get_player_id())
      origin = town and town:get_landing_location()
   end)
   if origin then return origin, 5 end
   pcall(function()
      local b = self:get_bounds()
      if b then
         local c = b:get_centroid():to_closest_int()
         origin = radiant.terrain.get_point_on_terrain(c) or c
         radius = 16
      end
   end)
   return origin, radius
end

local function _spawn(self, ret, origin, radius)
   local player_id = self._entity:get_player_id()
   local left, n = ret.stacks, 0
   while left > 0 do
      local item = radiant.entities.create_entity(ret.uri, { owner = player_id })
      local sc = item:get_component('stonehearth:stacks')
      local put = left
      if sc then
         put = math.min(left, math.max(1, sc:get_max_stacks() or left))
         sc:set_stacks(put)
      else
         put = 1
      end
      if ret.quality and ret.quality > 1 and radiant.entities.apply_quality then
         radiant.entities.apply_quality(item, ret.quality)
      end
      local spot = radiant.terrain.find_placement_point(origin, 1, radius)
      radiant.terrain.place_entity(item, spot or origin)
      left = left - put
      n = n + 1
   end
   return n
end

V908.recent = {}   -- the last 16 completions { building, surplus, returned }: read by the cell, no log
function V908._return_surplus(self)
   local all = self._sv._aoc_v908
   if type(all) ~= 'table' then return 0 end
   local items, surplus_n, returned_n = 0, 0, 0
   local origin, radius = V908._drop_origin(self)
   for material, banked in pairs(self._sv._banked_resources or {}) do
      local surplus = type(banked) == 'table' and math.floor(banked.count or 0) or 0
      if surplus > 0 then surplus_n = surplus_n + surplus end
      if surplus > 0 and type(all[material]) == 'table' and origin then
         for _, ret in ipairs(V908.plan_returns(all[material], surplus)) do
            items = items + _spawn(self, ret, origin, radius)
            _c.returned_stacks = _c.returned_stacks + ret.stacks
            returned_n = returned_n + ret.stacks
         end
      end
   end
   _c.returned_items = _c.returned_items + items
   if #V908.recent >= 16 then table.remove(V908.recent, 1) end
   V908.recent[#V908.recent + 1] = { building = self._entity:get_id(), surplus = surplus_n, returned = returned_n, items = items,
                                     drop = origin and { x = origin.x, y = origin.y, z = origin.z } or nil }
   return items
end

local function _pin(fn, name)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src):gsub('\\', '/')
   local p = V908.PINS[name]
   assert(src:find('monkey_patches/ace_building.lua', 1, true) and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' is not ACE\'s body: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local B = radiant.mods.require('stonehearth.components.building2.building')
   assert(type(B) == 'table', 'Building missing')
   assert(rawget(B, '_aoc_v908') == nil, 'already patched')
   _pin(B.try_bank_resource, 'try_bank_resource')
   local old_bank = B.try_bank_resource
   local old_complete = B._on_plan_complete   -- ACE's body, or V-679's wrapper of it
   B._aoc_v908 = true
   B.try_bank_resource = function(self, item, material, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old_bank(self, item, material, ...)
      end
      local uri_ok = item and item:is_valid()
      local snapshot
      if uri_ok then
         -- read before the original: the drop-off destroys the item right after banking
         local ok, s = pcall(function()
            local sc = item:get_component('stonehearth:stacks')
            return { item = item, stacks = sc and sc:get_stacks() or 1 }
         end)
         snapshot = ok and s or nil
      end
      local r = old_bank(self, item, material, ...)
      if r and snapshot then
         local ok, err = pcall(_record, self, item, material)
         if not ok then
            _c.faults = _c.faults + 1
            RF.once('v908.record', err)
         end
      end
      return r
   end
   B._on_plan_complete = function(self, ...)
      if not MPGate.latched() then
         _c.completions = _c.completions + 1
         local ok, n = pcall(V908._return_surplus, self)
         if not ok then
            _c.faults = _c.faults + 1
            RF.once('v908.return', n)
         elseif n > 0 and _c.delivered == 0 then
            _c.delivered = 1
            log:always('V908 DELIVERED #1 a finished building gave back %d item(s) of surplus material', n)
         end
         self._sv._aoc_v908 = nil
      end
      return old_complete(self, ...)
   end
end

function V908.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v908_fix', true) == false then
      log:always('PATCH v908_fix SKIPPED (kill switch mods.aoc.v908_fix=false)')
      return
   end
   if radiant.util.get_config('v908_census', false) == true then
      log:always('PATCH v908_fix SKIPPED (v908_census owns the bank seams)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v908_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v908', _c) end)
   log:always('PATCH v908_fix INSTALLED (a finished building gives back the banked material it did not use, as items next to the town\'s banner)')
end

return V908
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5601d066
