--[[
   V-506 delivery fixture (route aoc:drive_v506 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only, the world is never saved). The REAL town-progression delivery quest
   hearth_quest_cheer (requirements: all citizens happiness >= 35, five >= 65, 20 prepared_food) is started through the
   game master's own debug spawn (GameMaster:debug_trigger_campaign_encounter, the debugtools route): the real
   delivery-quest encounter posts its real bulletin. The page then opens that bulletin with
   App.bulletinBoard.showDialogView, the notification click's own call, and the V-506 fix judges the live dialog's
   rows. Nothing here calls the fix or the dialog.
     spawn      debug-spawn the encounter; report the new delivery-quest bulletin and the citizens' happiness
     state      the bulletin alive, the happiness census
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v506_cell'))
local PLAYER = 'player_1'
local VIEW = 'StonehearthDeliveryQuestBulletinDialog'

local fx = {}

local function _bulletins()
   local out = {}
   local ok = pcall(function()
      -- bulletin_board_service.lua:141-155: per-player datastore { bulletins, alerts }
      local data = stonehearth.bulletin_board:get_datastore(PLAYER):get_data()
      for id, b in pairs(data.bulletins or {}) do out[id] = b end
   end)
   return out, ok
end

local function _happiness(out)
   local n, ge35, ge65, minv = 0, 0, 0, nil
   pcall(function()
      for _, c in stonehearth.population:get_population(PLAYER):get_citizens():each() do
         if c and c:is_valid() then
            local hc = c:get_component('stonehearth:happiness')
            local v = hc and hc._sv and tonumber(hc._sv.current_happiness)
            if v then
               n = n + 1
               if v >= 35 then ge35 = ge35 + 1 end
               if v >= 65 then ge65 = ge65 + 1 end
               if not minv or v < minv then minv = v end
            end
         end
      end
   end)
   out.citizens, out.happy35, out.happy65 = n, ge35, ge65
   out.min_happiness = minv and math.floor(minv * 10) / 10 or -1
end

function CELL.spawn()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.bulletin_id == nil, 'already spawned')
      local before, okb = _bulletins()
      out.board_read_n = okb and 1 or 0
      local gm = stonehearth.game_master:get_game_master(PLAYER)
      assert(gm, 'no game master for player_1')
      gm:debug_trigger_campaign_encounter({ campaign_name = 'town_progression', encounter_name = 'hearth_quest_cheer' })
      local after = _bulletins()
      for id, b in pairs(after) do
         if before[id] == nil and b and b.get_ui_view and b:get_ui_view() == VIEW then
            fx.bulletin_id = id
            fx.bulletin = b
         end
      end
      assert(fx.bulletin_id, 'no new delivery-quest bulletin after the spawn')
      out.bulletin_id = fx.bulletin_id
      out.ui_view = VIEW
      _happiness(out)
      log:always('V506REAL carrier: hearth_quest_cheer bulletin %s posted through the game master debug spawn; citizens %d, happiness>=35 %d, >=65 %d, min %s',
         tostring(out.bulletin_id), out.citizens, out.happy35, out.happy65, tostring(out.min_happiness))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.state()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local now = _bulletins()
      out.bulletin_alive_n = (fx.bulletin_id and now[fx.bulletin_id]) and 1 or 0
      _happiness(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v506_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file de3d625c
