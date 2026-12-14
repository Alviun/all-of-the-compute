--[[
   V-547 host cell (route aoc:drive_v547 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, the world is never saved). Two REAL dispatch quests on player_1's bulletin board, both started
   through the live DispatchQuest controller (radiant.create_controller), so the bulletin, its data and its callback
   instance are the game's own:
     A  the 40 recipe-sharing definition as shipped (no abandon_out_edge) -- the affected case
     B  the same definition with an authored abandon_out_edge -- stock must still remove it and follow the edge
   The arc is a recorder: trigger_next_encounter only counts. The page drives the abandon (button, the dialog's own
   _callCallback, a direct RPC) between 'setup' and 'check'; 'cleanup' destroys both controllers.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v547_cell'))

local DEF = {
   title = 'i18n(stonehearth:data.gm.campaigns.amberstone.arcs.trigger.discovery.encounters.40_recipe_sharing.40_recipe_sharing_quest.title)',
   dialog_title = 'i18n(stonehearth:data.gm.campaigns.amberstone.arcs.trigger.discovery.encounters.40_recipe_sharing.40_recipe_sharing_quest.dialog_title)',
   text = 'i18n(stonehearth:data.gm.campaigns.amberstone.arcs.trigger.discovery.encounters.40_recipe_sharing.40_recipe_sharing_quest.text)',
   requirements = { { job = 'stonehearth:jobs:mason', job_level = 1 }, { job = 'stonehearth:jobs:weaver', job_level = 1 } },
   return_delay = '2d',
   xp_gained = 300,
}

local st = nil

local function V()
   local m = require 'patches.v547_dispatch_abandon'
   return m
end

local function copy(t)
   local o = {}
   for k, v in pairs(t) do o[k] = (type(v) == 'table') and copy(v) or v end
   return o
end

local function start(info, edges)
   local ctx = {
      player_id = 'player_1',
      arc = { trigger_next_encounter = function() edges.n = edges.n + 1 end },
      encounter = { get_info = function() return { out_edge = 'aoc_v547_cell_returned' } end },
   }
   local ctl = radiant.create_controller('stonehearth:game_master:encounters:dispatch_quest')
   ctl:start(ctx, info)
   return ctl
end

function CELL.drive(cmd, arg)
   local out = { ok_n = 0, cmd = tostring(cmd) }
   local ok, err = pcall(function()
      if cmd == 'setup' then
         assert(st == nil, 'already set up')
         V()._in_cell = true
         local edges = { n = 0 }
         local b = copy(DEF)
         b.abandon_out_edge = 'aoc_v547_cell_abandoned'
         local a = start(copy(DEF), edges)
         local bb = start(b, edges)
         st = { a = a, b = bb, edges = edges, a_id = a._sv.bulletin:get_id(), b_id = bb._sv.bulletin:get_id(),
                kept0 = V().counters.kept, passed0 = V().counters.passed }
         out.a_id = st.a_id
         out.b_id = st.b_id
         out.fix_live = V()._live ~= nil and 1 or 0
      elseif cmd == 'check' then
         assert(st, 'not set up')
         out.a_present = stonehearth.bulletin_board:get_bulletin(st.a_id) and 1 or 0
         out.b_present = stonehearth.bulletin_board:get_bulletin(st.b_id) and 1 or 0
         out.a_sv_bulletin = st.a._sv.bulletin and 1 or 0
         out.edges = st.edges.n
         out.a_out_edge = tostring(st.a._sv.resolved_out_edge)
         out.b_out_edge = tostring(st.b._sv.resolved_out_edge)
         out.kept = V().counters.kept - st.kept0
         out.passed = V().counters.passed - st.passed0
      elseif cmd == 'cleanup' then
         if st then
            pcall(function() st.a:destroy() end)
            pcall(function() st.b:destroy() end)
            out.a_left = (st.a_id and stonehearth.bulletin_board:get_bulletin(st.a_id)) and 1 or 0
            out.b_left = (st.b_id and stonehearth.bulletin_board:get_bulletin(st.b_id)) and 1 or 0
         end
         st = nil
         V()._in_cell = false
      else
         error('unknown cmd ' .. tostring(cmd))
      end
      out.ok_n = 1
   end)
   if not ok then
      out.err = tostring(err)
      log:always('V547CELL %s FAILED err=%s', tostring(cmd), out.err)
   end
   return out
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 84ca9dfa
