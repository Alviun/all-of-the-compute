-- V-1225 cell probes for the parts built in patches/v1225_b.lua and v1225_c.lua (merged into v1225_cell.lua's CELL).
local P = {}

local function _module()
   local ok, M = pcall(function()
      local m = require('patches.v1225_acelatent')
      return m
   end)
   return ok and M or nil
end

-- the live ConnectionComponent:set_connected_stats on a modelled component: one connector, a graph id, no threshold
function P.connection()
   local M = _module()
   if M then M._cell_active = true end
   local C = radiant.mods.require('stonehearth_ace.components.connection.connection_component')
   local marks = 0
   local self = { _entity = 'aoc v1225 cell', _sv = { connected_stats = {} },
                  _connections = { pipe = { max_connections = 2, connectors = { a = { max_connections = 1 } } } },
                  __saved_variables = { mark_changed = function() marks = marks + 1 end } }
   local ok, err = pcall(C.set_connected_stats, self, 'pipe', 'a', 5, 'graph1', nil)
   if M then M._cell_active = false end
   local st = self._sv.connected_stats.pipe
   local status = st and st.connectors.a and st.connectors.a.connected_to[5]
   return { call_ok_n = ok and 1 or 0, err = ok and '' or tostring(err):sub(1, 200),
            connections = st and st.num_connections or -1, graph = status and tostring(status.graph_id) or '', marks = marks }
end

-- the live DonationDialogEncounter:start up to and past the portrait choice; a bulletin it posts is removed again
function P.donation()
   local M = _module()
   if M then M._cell_active = true end
   local cls = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.donation_dialog_encounter')
   local self = setmetatable({ _sv = {} }, { __index = cls })
   local ctx = { player_id = 'player_1' }
   local info = { nodes = {}, choose_ctx_portrait = { 'file(a.png)', 'file(b.png)' } }
   local ok, err = pcall(cls.start, self, ctx, info)
   if M then M._cell_active = false end
   pcall(function()
      if self._sv.bulletin then stonehearth.bulletin_board:remove_bulletin(self._sv.bulletin) end
   end)
   local chosen = ctx.dialog_tree_ctx_portrait
   return { call_ok_n = ok and 1 or 0, err = ok and '' or tostring(err):sub(1, 200),
            portraits_error_n = (not ok and tostring(err):find("global 'portraits'", 1, true)) and 1 or 0,
            chosen = tostring(chosen), chosen_ok_n = (chosen == 'file(a.png)' or chosen == 'file(b.png)') and 1 or 0 }
end

return P
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2ab9bdbc
