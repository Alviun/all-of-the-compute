--[[
   V-371 read-only probe (manifest function v371_probe): the persisted weather
   queue, the calendar day and the season the live body and the stock body
   give for that day. Used by the weather-queue save/load leg
   (tools/cells/v371q.ps1). Works with the fix off: the module loads but the
   v371 branch is inert.
]]

local V371Handler = class()
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v371rpc'))

function V371Handler:v371_probe(session, response)
   local ok, err = pcall(function()
      -- plain require in a Lua closure, NOT a tail call: env.lua resolves the
      -- owning mod from this frame, and a tail call erases it.
      local V249 = require('patches.v249_seasons')
      local WS, CAL, SEA = stonehearth.weather, stonehearth.calendar, stonehearth.seasons
      local queue = (WS and WS._sv and WS._sv.next_weather_types) or {}
      local parts = {}
      for i, uri in ipairs(queue) do parts[i] = tostring(uri) end
      local day = CAL and CAL:get_day_since_epoch() or -1
      local season, completion = nil, nil
      if SEA then season, completion = SEA:get_season_for_day(day) end
      local stock_id = ''
      if type(V249._stock_get) == 'function' and SEA then
         local s = V249._stock_get(SEA, day)
         stock_id = s and tostring(s.id) or ''
      end
      local cur_uri = ''
      pcall(function()
         local cur = WS and WS._sv and WS._sv.current_weather_state
         cur_uri = cur and cur:get_uri() or ''
      end)
      -- Numeric mirrors only (V-360: booleans can reach the client empty).
      response:resolve({
         ok = true, ok_n = 1,
         queue = table.concat(parts, ','), qlen = #parts,
         day = day, season = season and tostring(season.id) or '', completion = completion or -1,
         stock_season = stock_id, v371_n = (V249._v371_on == true) and 1 or 0,
         override = tostring((WS and WS._sv and WS._sv.weather_override) or ''),
         current = cur_uri, stamp = (WS and WS._sv and WS._sv.current_weather_stamp) or -1,
      })
   end)
   if not ok then
      log:always('v371_probe fault: %s', tostring(err))
      response:resolve({ ok = false, reason = 'fault' })
   end
end

-- Disposable-world helper for the queue save leg: the benchmark world forces
-- a weather override (stonehearth:weather:test), which fills the queue with
-- the override instead of season draws. Clearing it regenerates the queue
-- through the live body (ACE set_weather_override(nil) -> _switch_weather).
-- Never meant for a player's world; the harness only calls it in the cell.
function V371Handler:v371_clear_override(session, response)
   local ok, err = pcall(function()
      local WS = stonehearth.weather
      local had = WS and WS._sv and WS._sv.weather_override
      if had ~= nil then WS:set_weather_override(nil) end
      local q = (WS and WS._sv and WS._sv.next_weather_types) or {}
      response:resolve({ ok = true, ok_n = 1, had = tostring(had or ''), qlen = #q, cleared_n = (had ~= nil) and 1 or 0 })
   end)
   if not ok then
      log:always('v371_clear_override fault: %s', tostring(err))
      response:resolve({ ok = false, reason = 'fault' })
   end
end

return V371Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file caf428d9
