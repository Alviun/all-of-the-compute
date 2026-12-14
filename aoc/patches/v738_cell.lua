--[[
   V-738 craft filter cell (route aoc:drive_v738 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). A disposable player_1 entity thinks through the installed craft_item action's start_thinking (the
   V059 body, which registers the canonical filter in AiService.ALL_FILTERS and the V290 mirror), its filter is asked
   about a real player_1 carpenter workbench, the entity is destroyed and the filter asked again. A weak-key table
   holds the entity's Lua wrapper; after the cell's own references end and two full collections, an entry left means
   something still reaches the crafter. A second entity that nothing holds is the witness control.
     run   all arms in one call
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v738_cell'))
local WS_TYPE = 'stonehearth:carpenter:workbench'

local function count(t)
   local n = 0
   for _ in pairs(t) do n = n + 1 end
   return n
end

function CELL.run()
   local V059 = require 'patches.v059_workshop'
   local Action = V059._action
   assert(Action and rawget(Action, '_sperf_v059') == true, 'v059_fix not installed')
   V059._v738.in_cell = true
   local res = { ok_n = 1, fix_on = V059._v738.on and 1 or 0 }
   local W0 = setmetatable({}, { __mode = 'k' })
   local W1 = setmetatable({}, { __mode = 'k' })
   local ws = nil
   local by_id0 = V059._v738.by_id
   local ok = pcall(function()
      ws = radiant.entities.create_entity(WS_TYPE, { owner = 'player_1' })
      local e0 = radiant.entities.create_entity('stonehearth:object:transient', { owner = 'player_1' })
      W0[e0] = true
      radiant.entities.destroy_entity(e0)
      e0 = nil

      local e = radiant.entities.create_entity('stonehearth:object:transient', { owner = 'player_1' })
      W1[e] = true
      res.crafter = e:get_id()
      local out = {}
      local ai = {
         set_think_output = function(_, o) out.fn = o.filter_fn end,
         set_debug_progress = function(_, msg) out.debug = msg end,
      }
      Action.start_thinking(nil, ai, e, { workshop_type = WS_TYPE })
      res.filter_n = type(out.fn) == 'function' and 1 or 0
      local ok1, v1 = pcall(out.fn, ws)
      res.live_answer = ok1 and tostring(v1) or ('err ' .. tostring(v1))
      radiant.entities.destroy_entity(e)
      e = nil
      local ok2, v2 = pcall(out.fn, ws)
      res.dead_answer = ok2 and tostring(v2) or ('err ' .. tostring(v2))
      out = nil
      ai = nil
   end)
   res.run_ok = ok and 1 or 0
   collectgarbage('collect')
   collectgarbage('collect')
   res.w_control = count(W0)
   res.w_crafter = count(W1)
   res.by_id_built = V059._v738.by_id - by_id0
   if ws then pcall(radiant.entities.destroy_entity, ws) end
   V059._v738.in_cell = false
   log:always('V738CELL run ok=%d filter=%s live=%s dead=%s w_control=%d w_crafter=%d by_id_built=%d',
      res.run_ok, tostring(res.filter_n), tostring(res.live_answer), tostring(res.dead_answer), res.w_control, res.w_crafter, res.by_id_built)
   return res
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v738_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 15f4ed37
