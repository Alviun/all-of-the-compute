--[[
   XRAYFALLBACK (client, gate xray_fallback, DEFAULT OFF -- awaiting the
   Codex deep review required for player-visible render changes; opt-in
   per session until then).

   Field request (Alviun 2026-08-24, screenshot evidence): buildings
   whose shell is mostly roof-classified geometry (stepped roofs down to
   the ground) vanish COMPLETELY in x-ray mode, because stock hides every
   roof entry unconditionally (building_vision_service.lua:574-576 on
   mode switch, :192-194 for late entries) while roads and floors stay.
   The x-ray intent is "look inside" -- a building with no walls has no
   inside to reveal, so hiding its roof erases it for no benefit.

   Fix: a roof entry stays VISIBLE in x-ray when no wall entry exists
   within its expanded XZ footprint ("a house without walls keeps its
   roof"). Wall origins are stamped on their entries as they register
   (_flat_renderer_changed wrap); roof footprints come from the entity's
   region_collision_shape bounds at its world location, cached on the
   roof entry. Any unreadable shape fails CLOSED to stock behavior
   (hide), so drift can only ever restore stock, never hide extra.

   Composition: installs AFTER v343_roof_visibility in the client
   registry; its wraps become the outer layer and always call through,
   so v343's ledger semantics are untouched.
]]

local XF = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('xrayfb'))

local _installed = false
local _c = { kept = 0, hidden = 0, walls_stamped = 0, bounds_fail = 0 }
XF.counters = _c

local MARGIN = 2

local function _gate_on()
   local enabled = radiant.util.get_config('xray_fallback', false)
   return enabled == true
end

local function _roof_bounds(entity)
   -- World-space XZ footprint of the roof piece; nil on any failure.
   local ok, b = pcall(function()
      local rcs = entity:get_component('region_collision_shape')
      if not rcs then return nil end
      local region = rcs:get_region()
      if not region then return nil end
      local r = region:get()
      if not r then return nil end
      local bb = r:get_bounds()
      local loc = radiant.entities.get_world_grid_location(entity)
      if not bb or not loc then return nil end
      return {
         minx = loc.x + bb.min.x - MARGIN, maxx = loc.x + bb.max.x + MARGIN,
         minz = loc.z + bb.min.z - MARGIN, maxz = loc.z + bb.max.z + MARGIN,
      }
   end)
   if ok then return b end
   return nil
end

local INFINITY = 999999999

local function _roof_has_walls(svc, entry)
   local b = entry._sperf_xf_bounds
   if not b then
      -- Fail closed to stock: treat as "has walls" so stock hiding runs.
      _c.bounds_fail = _c.bounds_fail + 1
      return true
   end
   local found = false
   local function scan(_, list)
      if found then return end
      for _, e in pairs(list) do
         local o = e._sperf_xf_origin
         if o and o.x >= b.minx and o.x <= b.maxx
               and o.z >= b.minz and o.z <= b.maxz then
            found = true
            return
         end
      end
   end
   for _, lookup in ipairs({ svc.pos_z_lookup, svc.neg_z_lookup,
                             svc.pos_x_lookup, svc.neg_x_lookup }) do
      if found then break end
      -- V301-EXEMPT: a scan failure falls through to stock hiding.
      pcall(function() lookup:visit(-INFINITY, INFINITY, scan) end)
   end
   return found
end

local function _apply_fallback(svc)
   -- Re-show every wall-less roof after stock has hidden them all.
   for _, entry in pairs(svc.roofs) do
      if not _roof_has_walls(svc, entry) then
         -- V301-EXEMPT: a failed set_visible leaves stock hiding intact.
         local ok = pcall(function() entry:set_visible(true) end)
         if ok then _c.kept = _c.kept + 1 end
      else
         _c.hidden = _c.hidden + 1
      end
   end
end

local function _install()
   local BVS = radiant.mods.require('stonehearth.services.client.building_vision.building_vision_service')
   assert(type(BVS) == 'table', 'BuildingVisionService saknas')
   assert(rawget(BVS, '_sperf_xf') == nil, 'already patched')
   assert(type(BVS._flat_renderer_changed) == 'function', '_flat_renderer_changed saknas')
   assert(type(BVS._roof_renderer_changed) == 'function', '_roof_renderer_changed saknas')
   assert(type(BVS._on_vision_changed) == 'function', '_on_vision_changed saknas')
   BVS._sperf_xf = true

   -- Stamp world origins on wall entries as they register, so roof
   -- footprint checks can run without touching native state later.
   local old_flat = BVS._flat_renderer_changed
   BVS._flat_renderer_changed = function(self, render_entity, widget_entity, render_node, origin, normal, start, structure_renderer, ...)
      local rets = { old_flat(self, render_entity, widget_entity, render_node, origin, normal, start, structure_renderer, ...) }
      -- V301-EXEMPT: a failed stamp only skips this wall in the scan.
      pcall(function()
         local id = widget_entity:get_id()
         local list = self.total_lookup[id]
         local entry = list and list[id]
         if entry and origin then
            entry._sperf_xf_origin = { x = origin.x, z = origin.z }
            _c.walls_stamped = _c.walls_stamped + 1
         end
      end)
      return unpack(rets)
   end

   -- Cache the roof footprint at registration; if x-ray is already the
   -- active mode, immediately re-show a wall-less late roof that stock
   -- (via the v343 layer) just hid.
   local old_roof = BVS._roof_renderer_changed
   BVS._roof_renderer_changed = function(self, render_entity, entity, render_node, structure_renderer, ...)
      local rets = { old_roof(self, render_entity, entity, render_node, structure_renderer, ...) }
      -- V301-EXEMPT: failures leave the stock hidden state.
      pcall(function()
         local id = entity:get_id()
         local entry = self.roofs[id]
         if entry then
            entry._sperf_xf_bounds = _roof_bounds(entity)
            if self._mode == 'xray' and _gate_on()
                  and not _roof_has_walls(self, entry) then
               entry:set_visible(true)
               _c.kept = _c.kept + 1
            end
         end
      end)
      return unpack(rets)
   end

   -- After stock applies a mode switch, restore wall-less roofs in x-ray.
   local old_vision = BVS._on_vision_changed
   BVS._on_vision_changed = function(self, new_mode, ...)
      local rets = { old_vision(self, new_mode, ...) }
      if new_mode == 'xray' and _gate_on() then
         -- V301-EXEMPT: a failed fallback pass leaves stock x-ray intact.
         pcall(function() _apply_fallback(self) end)
      end
      return unpack(rets)
   end
end

function XF.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   -- Read the gate at install ONLY to decide logging; the wraps read it
   -- live so the session flag governs behavior without a reinstall.
   local ok, err = pcall(_install)
   if ok then
      log:always('PATCH xray_fallback INSTALLED (wall-less roofs stay visible in x-ray; gate %s)',
         _gate_on() and 'ON' or 'off -- opt-in via mods.aoc.xray_fallback')
   else
      log:always('PATCH xray_fallback SKIPPED err=%s', tostring(err))
   end
end

return XF
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5d215f5c
