--[[
   V-503 debug-campaign carrier (route aoc:drive_v503 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only, the world is never saved). G-996: the game master's own debug spawn is an
   explicit native fixture. It starts the real ACE dragonborn_king wait_to_start (wait_for_requirements_met,
   days_elapsed >= 3, trigger_many of four waits). Once its children stand directly under the debug arc, the driver
   triggers ANOTHER campaign through the same route and GameMaster:_destroy_debug_campaign runs the real
   destroy_campaign. These commands only spawn and read the held objects; nothing here calls destroy_campaign,
   destroy_tree or inserts child nodes.
     spawn   debug-spawn dragonborn_king/wait_to_start
     arc     the debug campaign's trigger arc: direct children (names, own ctx, script alive); holds them
     after   read back the held campaign/arc/children after the other-campaign trigger
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v503_cell'))
local fx = {}

local function _module()
   local V = require 'patches.v503_campaignteardown'
   assert(type(V) == 'table', 'v503 module missing')
   return V
end

local function _counters(out)
   local c = _module().counters or {}
   for k, v in pairs(c) do out['v503_' .. k] = v end
   if fx.c0 then for k, v in pairs(c) do out['d_' .. k] = v - (fx.c0[k] or 0) end end
end

local function _mgr()
   local gm = stonehearth.game_master:get_game_master('player_1')
   return gm, gm and gm._sv and gm._sv._campaign_mgr
end

function CELL.spawn()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.campaign == nil, 'already spawned')
      local V = _module()
      assert(V._cell_active ~= true, 'cell flag is up')
      fx.c0 = {}
      for k, v in pairs(V.counters) do fx.c0[k] = v end
      local gm = _mgr()
      assert(gm, 'no game master for player_1')
      gm:debug_trigger_campaign_encounter({ campaign_name = 'dragonborn_king', encounter_name = 'wait_to_start' })
      local _, mgr = _mgr()
      fx.campaign = mgr and mgr:get_running('debug')
      assert(fx.campaign, 'no debug campaign after the spawn')
      fx.arc = fx.campaign._sv and fx.campaign._sv.trigger
      out.arc_n = fx.arc and 1 or 0
      out.days = stonehearth.calendar:get_elapsed_days()   -- what the days_elapsed requirement reads (node.lua:148-149)
      log:always('V503DBG dragonborn_king wait_to_start spawned through the game master debug route (arc=%s)', tostring(out.arc_n))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

local function _children(out)
   local names, own, alive = {}, 0, 0
   local list = (fx.arc and fx.arc._sv and fx.arc._sv.child_nodes) or {}
   for _, node in ipairs(list) do
      names[#names + 1] = tostring(node._sv and node._sv.node_name)
      local ctx = node._sv and node._sv.ctx
      if ctx and ctx._sv and ctx._sv.node == node then own = own + 1 end
      if node._sv and node._sv.script then alive = alive + 1 end
   end
   out.children = #list
   out.child_names = table.concat(names, ',')
   out.children_own_ctx = own
   out.children_script_alive = alive
   return list
end

function CELL.arc()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.campaign, 'not spawned')
      local list = _children(out)
      if #list >= 2 then
         fx.held = {}
         for i, node in ipairs(list) do fx.held[i] = node end
      end
      out.held = fx.held and #fx.held or 0
      local _, mgr = _mgr()
      out.same_campaign_n = (mgr and mgr:get_running('debug') == fx.campaign) and 1 or 0
      out.days = stonehearth.calendar:get_elapsed_days()   -- what the days_elapsed requirement reads (node.lua:148-149)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.after()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.campaign and fx.held, 'no held children')
      local _, mgr = _mgr()
      out.old_campaign_replaced_n = (mgr and mgr:get_running('debug') ~= fx.campaign) and 1 or 0
      out.old_trigger_arc_cleared_n = (fx.campaign._sv and fx.campaign._sv.trigger == nil) and 1 or 0
      out.old_arc_ctx_n = (fx.arc and fx.arc._sv and fx.arc._sv.ctx) and 1 or 0
      local scripts, ctxs = 0, 0
      for _, node in ipairs(fx.held) do
         if node._sv and node._sv.script then scripts = scripts + 1 end
         if node._sv and node._sv.ctx and node._sv.ctx._sv and node._sv.ctx._sv.parent_node then ctxs = ctxs + 1 end
      end
      out.held = #fx.held
      out.held_script_alive = scripts
      out.held_parent_links = ctxs
      out.arc_children_left = #((fx.arc and fx.arc._sv and fx.arc._sv.child_nodes) or {})
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v503_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file afe74cf2
