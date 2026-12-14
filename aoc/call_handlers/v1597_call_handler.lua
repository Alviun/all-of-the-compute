--[[
   V-1597 server half (aoc/ui/perf_probe/v1597_back_to_map.js; gate v1597_fix, default on; kill switch
   mods.aoc.v1597_fix=false). aoc:v1597_capture, called from the banner view of a new single-player world before the
   camp is founded: the player's kingdom, the final game options (the start package, pets and gold as the loadout
   screen sent them), the custom game data and the group (the roster's chosen gender per slot, in slot order) as ACE
   builds a starting roster from citizens (stonehearth_ace:server_construct_starting_roster,
   call_handlers/new_game_call_handler.lua:74, without writing a file). Refused, so the page keeps the banner view: in
   a multiplayer session, once a banner stands or the camp is placed (ACE's create_camp_command sets the banner before
   pop:place_camp), for a crew that came in through a reembark (its spec carries more than a starting roster can),
   with an empty roster slot, without ACE, and with the switch off. It changes nothing in the world.
]]

local MPGate = require 'lib.mp_gate'

local V1597CallHandler = class()

local function _off()
   if radiant.util.get_config('patches_enabled', true) == false then return true end
   local v = radiant.util.get_config('v1597_fix', true)
   return v == false
end

function V1597CallHandler:v1597_capture(session, response)
   if _off() then
      response:reject({ error = 'off' })
      return
   end
   local pid = session.player_id
   local ok, err = pcall(function()
      if MPGate.latched() or MPGate.is_mp_now() then error('multiplayer', 0) end
      local pop = stonehearth.population:get_population(pid)
      local town = stonehearth.town:get_town(pid)
      if not (pop and town) then error('no population', 0) end
      if pop:is_camp_placed() then error('camp placed', 0) end
      if town:get_banner() then error('banner placed', 0) end
      local options = pop:get_game_options() or {}
      if options.reembark_spec then error('reembark crew', 0) end
      -- the group is the roster's chosen gender per slot, in slot order (game_creation_service.lua:767-787); the
      -- population also holds the other-gender copies until create_camp_command destroys them
      local citizens = {}
      for i, entry in ipairs(pop:get_generated_citizens() or {}) do
         local c = type(entry) == 'table' and entry.current_gender and entry[entry.current_gender]
         if not (c and c:is_valid()) then error('roster slot ' .. i .. ' empty', 0) end
         citizens[#citizens + 1] = c
      end
      if #citizens == 0 then error('no citizens', 0) end
      local kingdom = stonehearth.player:get_kingdom(pid)
      local custom = stonehearth.game_creation and stonehearth.game_creation._sv and stonehearth.game_creation._sv._custom_game_data or {}
      _radiant.call('stonehearth_ace:server_construct_starting_roster', 'aoc_v1597', citizens)
         :done(function(r)
               response:resolve({ ok = 1, kingdom = kingdom, options = options, custom = custom,
                                  roster = r and r.roster, count = #citizens })
            end)
         :fail(function(e)
               response:reject({ error = 'roster: ' .. tostring(e and (e.error or e.message) or e) })
            end)
   end)
   if not ok then
      response:reject({ error = tostring(err) })
   end
end

return V1597CallHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 56d63ca7
