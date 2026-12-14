--[[
   Debugtools UI delivery fixture (route aoc:drive_v742 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only, the world is never saved) for the page cell tools/cells/dtdeliver.ps1
   (V-739, V-631, V-632, V-633, V-740, V-742). It only lays out what the page then uses through debugtools' own
   dock icons, close buttons and the game's selection call; nothing in a product path is wrapped or called here.
     encounter  G-996 explicit native fixture: GameMaster:debug_trigger_campaign_encounter starts the real ACE
                dragonborn_king wait_to_start (a wait_for_requirements_met node, which the object browser shows with
                a 500 ms progress poll); returns the encounter controller's address for the object browser
     citizens   two citizen addresses of player_1 for real selections
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v742_cell'))

local function _gm()
   local gm = stonehearth.game_master:get_game_master('player_1')
   assert(gm, 'no game master for player_1')
   return gm
end

function CELL.encounter()
   local out = {}
   local gm = _gm()
   gm:debug_trigger_campaign_encounter({ campaign_name = 'dragonborn_king', encounter_name = 'wait_to_start' })
   local node = gm._debug_enc_node
   assert(node and node.__saved_variables, 'no debug encounter node after the spawn')
   out.uri = node.__saved_variables:get_address()
   local script = node._sv and node._sv.script
   out.script_uri = script and script.__saved_variables and script.__saved_variables:get_address() or ''
   out.node_name = tostring(node._sv and node._sv.node_name)
   log:always('DTDELIVER fixture: dragonborn_king/wait_to_start through the game master debug route (%s, script %s)', out.uri, out.script_uri)
   return out
end

function CELL.citizens()
   local out = { uris = '' }
   local pop = stonehearth.population:get_population('player_1')
   assert(pop, 'no player_1 population')
   local uris = {}
   for _, c in pop:get_citizens():each() do
      if c and c:is_valid() then
         uris[#uris + 1] = 'object://game/' .. c:get_id()
         if #uris == 2 then break end
      end
   end
   assert(#uris == 2, 'fewer than two citizens')
   out.uris = table.concat(uris, ',')
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[cmd]
   assert(type(f) == 'function' and cmd ~= 'drive', 'unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a9fd9838
