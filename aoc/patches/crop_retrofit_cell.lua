--[[
   CROP_RETROFIT_CELL (gate crop_retrofit_cell, default OFF; disposable
   bench-world cell). Reproduces the save-bound blank-farm mechanism and
   proves the retrofit: overwrites player_1's crop list with STOCK-SHAPED
   rows (no field_types -- exactly what a save ever played without ACE,
   or with a pre-field_types ACE, carries) before the first palette
   request. With crop_list_retrofit OFF the ACE palette filter drops
   every row (blank window = bug reproduced); with it ON (default) the
   rows are backfilled and the palette is full.
   Mutates the disposable bench world only; never registered as default.
]]

local CropRetrofitCell = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('crop_retrofit_cell'))
local _installed = false

function CropRetrofitCell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('crop_retrofit_cell', false) ~= true then
      return
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
      radiant.on_game_loop_once('crop retrofit cell', function()
         local ok, err = pcall(function()
            local fs = stonehearth.farming
            assert(fs, 'farming service missing')
            local all = rawget(fs, '_all_crops')
            assert(type(all) == 'table', '_all_crops missing')
            local kingdom = stonehearth.population:get_population('player_1'):get_kingdom()
            local initial = (rawget(fs, '_initial_crops') or {})[kingdom] or {}
            -- Exact STOCK builder shape (farming_service.lua:176-185):
            -- no field_types on any row.
            local list = {}
            local n = 0
            for key, crop in pairs(all) do
               list[key] = {
                  crop_key = key,
                  crop_type = crop.crop_type,
                  crop_info = fs:get_crop_details(crop.crop_type),
                  crop_level_requirement = crop.level_requirement,
                  ordinal = crop.ordinal,
                  initial_crop = initial[key],
               }
               n = n + 1
            end
            fs._data.player_crops['player_1'] = list
            fs.__saved_variables:mark_changed()
            log:always('CROPCELL injected stock-shaped list rows=%d (no field_types)', n)
         end)
         if not ok then
            log:always('CROPCELL FAIL err=%s', tostring(err))
         end
      end)
   end)
   log:always('PATCH crop_retrofit_cell INSTALLED (stock-shape injector armed)')
end

return CropRetrofitCell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 448f8c37
