
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v188'))

local V188 = {}

local _installed = false
local _c = { calls = 0, terminal_hits = 0, lookups_saved = 0, err = 0 }
V188.counters = _c

-- true when fn is Ethereal Storage's listed copy of _is_storage_higher_priority_for_item (reseat on, reseat_fix)
function V188.es_copy(fn)
   local w = require('lib.reseat').known_copy(fn)
   return w ~= nil and w.mod == 'ethereal_storage' and w.src:find('es_restock_director', 1, true) ~= nil
end

-- Ethereal Storage's body (es_restock_director.lua:42-67) with the terminal storage component taken from the local
-- instead of a second get_component; universal storage is asked at call time, as the mod does
function V188.es_body(self, item, new_storage_comp)
   _c.calls = _c.calls + 1
   local current_storage = self._inventory:container_for(item)
   local current_storage_comp = current_storage and current_storage:get_component('stonehearth:storage')
   if not current_storage or not current_storage_comp:get_passed_items()[item:get_id()] then
      return true
   end
   if current_storage_comp:get_type() == 'input_crate' then
      if new_storage_comp:get_type() ~= 'input_crate' then
         return false
      end
   else
      if new_storage_comp:get_type() == 'input_crate' then
         return true
      elseif new_storage_comp:get_type() == 'crate' and not stonehearth_ace.universal_storage:is_universal_storage_uri(new_storage_comp._entity:get_uri()) and
            (current_storage_comp:get_type() == 'output_crate' or stonehearth_ace.universal_storage:is_universal_storage_uri(current_storage_comp._entity:get_uri())) then
         return true
      end
   end
   _c.terminal_hits = _c.terminal_hits + 1
   _c.lookups_saved = _c.lookups_saved + 1
   return new_storage_comp:get_input_bin_priority() > current_storage_comp:get_input_bin_priority()
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table', 'RestockDirector saknas')
   assert(rawget(RD, '_sperf_v188') == nil, 'already patched')
   local d = debug.getinfo(RD._is_storage_higher_priority_for_item, 'S')
   local ace = d.short_src:find('restock_director', 1, true) and (d.linedefined == 871 or d.linedefined == 891)
   -- Ethereal Storage's own copy of the body (lib/reseat.lua BODIES): the same saved lookup over its logic
   local es = (not ace) and V188.es_copy(RD._is_storage_higher_priority_for_item)
   assert(ace or es, 'metoden moved/wrapped: ' .. tostring(d.short_src) .. '@' .. tostring(d.linedefined))
   RD._sperf_v188 = true
   V188._stock_fn = RD._is_storage_higher_priority_for_item
   V188._kind = es and 'es' or 'ace'
   if es then
      RD._is_storage_higher_priority_for_item = V188.es_body
      return
   end

   RD._is_storage_higher_priority_for_item = function(self, item, new_storage_comp)
      _c.calls = _c.calls + 1
      local current_storage = self._inventory:container_for(item)
      local current_storage_comp = current_storage and current_storage:get_component('stonehearth:storage')
      if not current_storage or not current_storage_comp:get_passed_items()[item:get_id()] then
         return true
      end

      if current_storage_comp:get_type() == 'input_crate' then
         if new_storage_comp:get_type() ~= 'input_crate' then
            return false
         end
      else
         if new_storage_comp:get_type() == 'input_crate' then
            return true
         elseif new_storage_comp:get_type() == 'crate' and
               (current_storage_comp:get_type() == 'output_crate' or current_storage_comp:get_type() == 'stockpile') then
            return true
         end
      end

      _c.terminal_hits = _c.terminal_hits + 1
      _c.lookups_saved = _c.lookups_saved + 1
      return new_storage_comp:get_input_bin_priority() > current_storage_comp:get_input_bin_priority()
   end
end

function V188.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v188_fix', true) ~= true then
      log:always('PATCH v188_fix SKIPPED (kill switch mods.aoc.v188_fix=false)')
      return
   end
   if radiant.util.get_config('k043_census', false) == true then
      log:always('PATCH v188_fix SKIPPED (k043_census aktiv -- omsesidigt exklusiva)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v188_fix %s%s',
      ok and ('INSTALLED (terminal reuses fetched storage component' .. (V188._kind == 'es' and '; over Ethereal Storage\'s copy' or '') .. ')') or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V188
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c47f77d9
