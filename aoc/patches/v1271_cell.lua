--[[
   V-1271 harness fixture (route aoc:drive_v1271 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only, nothing at load). One synchronous RPC that writes nothing to the world.
     run   The LIVE CrafterInfoController._create_maps (V-789's wrapper with V-1271 inside it, or ACE's own body when
           the switch is off) is called on a stand-in controller whose player has no population: a plain table with
           the class as its index, a recipe map that counts its clears and order lists that should be emptied. The
           call is protected; reported: whether it raised and with what, the clears, whether the order lists were
           emptied, whether resources.load_json is ACE's again afterwards, and a control call on the same stand-in
           with a player that has a population is not made (the real build is player_1's own at load).
]]

local CELL = {}
local CIC_PATH = 'stonehearth_ace.services.server.crafter_info.crafter_info_controller'
local NOBODY = 'aoc_v1271_nobody'

local function V()
   local m = require 'patches.v789_crafteralias'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

function CELL.drive(cmd, arg)
   assert(cmd == 'run', 'unknown cmd ' .. tostring(cmd))
   local V789 = V()
   local CIC = radiant.mods.require(CIC_PATH)
   local r = { has_population = stonehearth.population:get_population(NOBODY) ~= nil and 1 or 0 }
   local cleared = 0
   local stand_in = setmetatable({ _sv = { player_id = NOBODY, _order_lists = { 'cell' } }, _formatted_recipes = {},
      _recipe_map = { clear = function() cleared = cleared + 1 end, add = function() error('the stand-in maps nothing') end } },
      { __index = CIC })
   local load_before = radiant.resources.load_json
   local n0 = V789.counters.nopop or 0
   V789._cell_active = true
   local ok, err = pcall(function() CIC._create_maps(stand_in) end)
   V789._cell_active = nil
   r.raised = not ok
   r.err = ok and '' or tostring(err):sub(1, 200)
   r.pop_error = (not ok and tostring(err):find("attempt to index local 'pop'", 1, true) ~= nil) and 1 or 0
   r.cleared = cleared
   r.orders_empty = next(stand_in._sv._order_lists) == nil
   r.load_json_back = radiant.resources.load_json == load_before
   r.nopop = (V789.counters.nopop or 0) - n0
   return r
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 571d1f5a
