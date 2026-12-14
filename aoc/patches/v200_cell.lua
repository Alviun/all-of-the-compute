
local V200Cell = {}

local _installed = false

local function _run_cell(k)
   local H = require 'call_handlers.perf_call_handler'
   assert(type(H.get_farm_crop_palette) == 'function', 'endpointen saknas')

   local session = { player_id = 'player_1' }
   local result = nil
   local response = { resolve = function(_, r) result = r end }
   H.get_farm_crop_palette(H, session, response)
   k.responded = (result ~= nil) and 1 or 0
   k.not_legacy = (result and result.legacy == nil and type(result.all_crops) == 'table') and 1 or 0

   local full = stonehearth.farming:get_all_crop_types(session)
   local proj = result and result.all_crops or {}

   local missing, extra, field_diff = 0, 0, 0
   local rows = 0
   for kk, v in pairs(full) do
      if type(v) == 'table' and v.field_types ~= nil and type(v.crop_info) == 'table' then
         local p = proj[kk]
         if p == nil then
            missing = missing + 1
         else
            rows = rows + 1
            if not (p.crop_key == v.crop_key and p.crop_type == v.crop_type
                  and p.crop_level_requirement == v.crop_level_requirement
                  and p.ordinal == v.ordinal
                  and p.initial_crop == v.initial_crop
                  and rawequal(p.field_types, v.field_types)
                  and p.crop_info.icon == v.crop_info.icon
                  and p.crop_info.name == v.crop_info.name
                  and p.crop_info.description == v.crop_info.description
                  and rawequal(p.crop_info.preferred_seasons, v.crop_info.preferred_seasons)) then
               field_diff = field_diff + 1
            end
         end
      elseif proj[kk] ~= nil then
         extra = extra + 1
      end
   end
   for kk in pairs(proj) do
      if full[kk] == nil then
         extra = extra + 1
      end
   end
   k.rows = rows
   k.parity = (missing == 0 and extra == 0 and field_diff == 0 and rows > 0) and 1 or 0
end

function V200Cell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v200cell'))
   if radiant.util.get_config('v200_cell', false) ~= true then
      return
   end
   local nonce = tostring(radiant.util.get_config('v200_nonce', 'none'))
   radiant.set_realtime_timer('v200 cell start', 25000, function()
      local k = { responded = -1, not_legacy = -1, rows = -1, parity = -1, err = 0 }
      local okc, errc = pcall(_run_cell, k)
      if not okc then
         k.err = k.err + 1
         log:always('V200CELL korfel: %s', tostring(errc))
      end
      log:always('V200CELL RESULT nonce=%s schema=1 responded=%d not_legacy=%d rows=%d parity=%d err=%d',
         nonce, k.responded, k.not_legacy, k.rows, k.parity, k.err)
   end)
end

return V200Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 21676fb7
