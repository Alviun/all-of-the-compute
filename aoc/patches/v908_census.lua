--[[
   V-908 read-only census (gate v908_census, default off; server; no product change). ACE's building bank:
   try_bank_resource (ace_building.lua:180-224) books every stack of a delivered item against the material's remaining
   cost and the item is destroyed by the drop-off; _on_plan_complete (:347-359) then sets _banked_resources = {}, so a
   positive banked count at completion is material that was delivered and never built in. Rows:
     V908BANK  each delivery that left the material's remaining cost at or below 0 (the overshoot of that delivery)
     V908END   at each plan completion, before ACE clears the bank: every material with a positive banked count and the
               item uris and stacks banked for it
   Pass-through wrappers installed after V-590 (pins try_bank_resource at install) and V-679 (wraps _on_plan_complete);
   bookkeeping in pcall, originals unprotected.
]]

local V908C = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v908'))
local _installed = false
local _c = { banks = 0, overshoots = 0, completions = 0, surplus_materials = 0, surplus_stacks = 0 }
V908C.counters = _c
local _items = setmetatable({}, { __mode = 'k' })   -- building component -> material -> uri -> stacks banked

local function _id(self)
   local ok, id = pcall(function() return self._entity:get_id() end)
   return ok and id or -1
end

function V908C.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v908_census', false) ~= true then return end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      local B = radiant.mods.require('stonehearth.components.building2.building')
      assert(type(B) == 'table' and type(B.try_bank_resource) == 'function' and type(B._on_plan_complete) == 'function', 'building bank missing')
      local old_bank = B.try_bank_resource
      B.try_bank_resource = function(self, item, material, ...)
         local uri, stacks, mat = nil, 1, material
         pcall(function()
            if radiant.util.is_number(mat) then mat = self._registered_materials_by_entity[mat] end
            uri = item:get_uri()
            local sc = item:get_component('stonehearth:stacks')
            stacks = sc and sc:get_stacks() or 1
         end)
         local before = mat and self._sv.resource_cost[mat]
         local r = old_bank(self, item, material, ...)
         pcall(function()
            if r and mat then
               _c.banks = _c.banks + 1
               local per = _items[self] or {}
               _items[self] = per
               per[mat] = per[mat] or {}
               per[mat][uri] = (per[mat][uri] or 0) + stacks
               local after = self._sv.resource_cost[mat]
               if before and after == nil then
                  _c.overshoots = _c.overshoots + 1
                  log:always('V908BANK building=%d material=%s uri=%s stacks=%d remaining_before=%s overshoot=%d',
                     _id(self), tostring(mat), tostring(uri), stacks, tostring(before), stacks - before)
               end
            end
         end)
         return r
      end
      local old_complete = B._on_plan_complete
      B._on_plan_complete = function(self, ...)
         pcall(function()
            _c.completions = _c.completions + 1
            local parts = {}
            for mat, banked in pairs(self._sv._banked_resources or {}) do
               if type(banked) == 'table' and (banked.count or 0) > 0 then
                  _c.surplus_materials = _c.surplus_materials + 1
                  _c.surplus_stacks = _c.surplus_stacks + banked.count
                  local uris = {}
                  for u, s in pairs((_items[self] or {})[mat] or {}) do uris[#uris + 1] = tostring(u) .. 'x' .. s end
                  table.sort(uris)
                  parts[#parts + 1] = string.format('%s=%d[%s]', tostring(mat), banked.count, table.concat(uris, ','))
               end
            end
            table.sort(parts)
            log:always('V908END building=%d surplus_materials=%d surplus=%s', _id(self), #parts, table.concat(parts, ' '))
         end)
         local r = { old_complete(self, ...) }
         pcall(function()
            local left = 0
            for _ in pairs(self._sv._banked_resources or {}) do left = left + 1 end
            log:always('V908END building=%d after_ace bank_entries=%d', _id(self), left)
         end)
         return unpack(r)
      end
   end)
   log:always('PATCH v908_census %s', ok and 'INSTALLED (read-only: bank overshoots and the surplus ACE clears at plan completion)' or ('SKIPPED err=' .. tostring(err)))
end

return V908C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file faddb851
