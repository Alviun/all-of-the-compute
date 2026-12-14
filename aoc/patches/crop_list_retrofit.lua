--[[
   CROP_LIST_RETROFIT (gate crop_list_retrofit, default ON; kill switch
   crop_list_retrofit=false). ACE caches each player's crop list after
   its first request. A request during new-world startup can arrive before
   kingdom crop data is available and cache an empty table for the live
   session. Persisted stock-shaped rows can also lack ACE's field_types.

   Fix: rebuild an empty cache once authoritative kingdom data is ready,
   using the original stock/ACE method. Also backfill missing
   field_types/crop_info on rows whose key exists in current _all_crops.
   Herbalist-only rows legitimately lack field_types and remain untouched.

   Seam: wraps the LIVE class method (ace_farming_service patches the
   base class; live instances resolve there), post-call and read-mostly.
]]

local CropRetrofit = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('crop_retrofit'))
local _installed = false
local _c = { retrofitted = 0, empty_seen = 0, empty_rebuilt = 0, empty_deferred = 0, empty_errors = 0 }
CropRetrofit.counters = _c

local function _try_rebuild_empty(self, session, list, old, args)
   if type(list) ~= 'table' or next(list) ~= nil then
      return list, false, 'not_empty'
   end

   local player_id = session and session.player_id
   local data = rawget(self, '_data')
   local caches = data and data.player_crops
   local all = rawget(self, '_all_crops')
   local initial = rawget(self, '_initial_crops')
   local population_service = stonehearth and stonehearth.population
   if player_id == nil or type(caches) ~= 'table' or caches[player_id] ~= list
         or type(all) ~= 'table' or next(all) == nil
         or type(initial) ~= 'table' or not population_service
         or type(population_service.get_population) ~= 'function' then
      return list, false, 'service_not_ready'
   end

   local population = population_service:get_population(player_id)
   if not population or type(population.get_kingdom) ~= 'function' then
      return list, false, 'population_not_ready'
   end
   local kingdom = population:get_kingdom()
   if type(kingdom) ~= 'string' or kingdom == '' or type(initial[kingdom]) ~= 'table' then
      return list, false, 'kingdom_not_ready'
   end

   -- Clear only the exact empty table returned by the original method.
   -- If rebuilding fails or remains empty, restore that table so callers
   -- see the same fail-open result and a later request may try again.
   caches[player_id] = nil
   local ok, fresh = pcall(old, self, session, unpack(args, 1, args.n))
   if not ok or type(fresh) ~= 'table' or next(fresh) == nil
         or caches[player_id] ~= fresh then
      caches[player_id] = list
      _c.empty_deferred = _c.empty_deferred + 1
      return list, false, not ok and ('builder_error=' .. tostring(fresh)) or 'builder_still_empty'
   end

   _c.empty_rebuilt = _c.empty_rebuilt + 1
   if _c.empty_rebuilt <= 3 then
      log:always('crop_list_retrofit: rebuilt startup-empty cache for %s (%d)',
         tostring(player_id), _c.empty_rebuilt)
   end
   return fresh, true, 'rebuilt'
end

CropRetrofit._try_rebuild_empty = _try_rebuild_empty

function CropRetrofit.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('crop_list_retrofit', true) == false then
      log:always('PATCH crop_list_retrofit SKIPPED (kill switch crop_list_retrofit=false)')
      return
   end
   local ok, err = pcall(function()
      local FS = radiant.mods.require('stonehearth.services.server.farming.farming_service')
      assert(type(FS) == 'table', 'class missing')
      assert(type(FS._get_crop_list) == 'function', '_get_crop_list missing')
      assert(rawget(FS, '_sperf_crop_retrofit') == nil, 'already patched')
      local d = debug.getinfo(FS._get_crop_list, 'S')
      local src = tostring(d and d.short_src or '')
      -- Owner guard: stock or the ACE monkey patch may own the body;
      -- any third-party owner => loud SKIP, stock retained.
      if not (src:find('farming_service', 1, true)
            or src:find('ace_farming_service', 1, true)) then
         error('_get_crop_list not stock/ACE-owned (' .. src .. ')', 0)
      end
      FS._sperf_crop_retrofit = true

      local old = FS._get_crop_list
      FS._get_crop_list = function(self, session, ...)
         local list = old(self, session, ...)
         local changed = false
         local args = { n = select('#', ...), ... }
         local was_empty = type(list) == 'table' and next(list) == nil
         if was_empty then _c.empty_seen = _c.empty_seen + 1 end
         local rebuilt_ok, rebuilt, did_rebuild, rebuild_reason = pcall(
            _try_rebuild_empty, self, session, list, old, args)
         if rebuilt_ok then
            list = rebuilt
            changed = did_rebuild
            if was_empty and not did_rebuild and _c.empty_seen <= 5 then
               log:always('crop_list_retrofit: startup-empty cache deferred for %s reason=%s',
                  tostring(session and session.player_id), tostring(rebuild_reason))
            end
         elseif was_empty then
            _c.empty_errors = _c.empty_errors + 1
            if _c.empty_errors <= 5 then
               log:always('crop_list_retrofit: startup-empty recovery error for %s err=%s',
                  tostring(session and session.player_id), tostring(rebuilt))
            end
         end

         local retrofit_ok, did_retrofit = pcall(function()
            if type(list) ~= 'table' then return end
            local all = rawget(self, '_all_crops')
            if type(all) ~= 'table' then return end
            local mutated = false
            for key, row in pairs(list) do
               if type(row) == 'table' and row.field_types == nil then
                  local crop = all[key]
                  if type(crop) == 'table' then
                     local crop_info = row.crop_info
                     if row.crop_info == nil and type(self.get_crop_details) == 'function' then
                        crop_info = self:get_crop_details(crop.crop_type)
                     end
                     row.field_types = crop.field_types or { farm = true }
                     row.crop_info = crop_info
                     if row.crop_key == nil then row.crop_key = key end
                     mutated = true
                     _c.retrofitted = _c.retrofitted + 1
                     if _c.retrofitted <= 5 then
                        log:always('crop_list_retrofit: backfilled %s (%d)',
                           tostring(key), _c.retrofitted)
                     end
                  end
               end
            end
            return mutated
         end)
         if retrofit_ok and did_retrofit then
            changed = true
         end
         if changed and self.__saved_variables
               and type(self.__saved_variables.mark_changed) == 'function' then
            pcall(self.__saved_variables.mark_changed, self.__saved_variables)
         end
         return list
      end
   end)
   if ok then
      log:always('PATCH crop_list_retrofit INSTALLED (startup-empty cache recovery + stock-shaped row retrofit)')
   else
      log:always('PATCH crop_list_retrofit SKIPPED err=%s', tostring(err))
   end
end

return CropRetrofit
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e9e586d7
