--[[
   V-762 fix/control cell (route aoc:drive_v762 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, on a save whose player_1 game master runs the trader campaign). The fix leg runs aoc/patches/
   v762_waitguard.lua (v762_fix=true), the control leg stock (v762_fix=false); the module's cell flag keeps its receipt.

   Each scenario starts one real trader wait encounter (tier_N_shops: "1m", destroy_on_trigger) through the real arc's
   debug_trigger_edge, records its absolute deadline, and a per-game-loop observer records the game time its encounter
   node was destroyed (its _sv.ctx cleared), i.e. when the shop edge was triggered. At harness speed one RPC round trip
   outlasts the 1m wait, so the town calls of A and B run inside the setup call (`now` < deadline proves it).
     A setup{edge, mode='resume'}   TownService:continue_town('player_1') on the unsuspended town
                                    (TownService -> Town -> GameMaster -> Campaign -> Arc -> Encounter -> WaitEncounter);
                                    fix: the same timer handle stays, trigger at the deadline; control: a new 0-remaining
                                    timer, trigger at once, and the orphan fires at the deadline into the stock assert
     B setup{edge, mode='paired'}   suspend_town + continue_town; both legs keep the deadline
     C setup{edge, mode='orphan'}   injects an orphan in this session exactly as stock continue() makes one (the stock
                                    body itself; not a saved/loaded orphan), then 'retrigger' asks the arc for the same
                                    edge again; fix: the orphan fire is ignored; control: stock re-runs the arc edge,
                                    which asserts or (trigger_one -> none) deregisters the same-name owner. Owner
                                    identity before/after is bound offline on the real arc.lua (v762 test O1-O3).
   state returns per scenario the deadline, the destroy time, the timer identity facts and the module counters.
   cleanup removes the observer and lowers the cell flag. The world is never saved.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v762_cell'))
local S = { scen = {}, loop = nil }

local function _now()
   local ok, v = pcall(function() return stonehearth.calendar:get_elapsed_time() end)
   return ok and v or -1
end

local function _module()
   local m = require 'patches.v762_waitguard'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

-- The arc (a game-master node with an in-edge map) that owns `edge`, found by walking child nodes from player_1's GM.
local function _find_arc(edge)
   local gm = stonehearth.game_master:get_game_master('player_1')
   assert(gm, 'no game master for player_1')
   local seen, found = {}, nil
   local function walk(node, depth)
      if found or node == nil or seen[node] or depth > 8 then return end
      seen[node] = true
      local sv = node._sv
      if type(sv) ~= 'table' then return end
      if type(sv.in_edges) == 'table' and sv.in_edges[edge] ~= nil and sv.encounters ~= nil then
         found = node
         return
      end
      for _, child in ipairs(sv.child_nodes or {}) do walk(child, depth + 1) end
   end
   walk(gm, 0)
   assert(found, 'no arc with in_edge ' .. tostring(edge))
   return found
end

local function _ensure_loop()
   if S.loop then return end
   S.loop = radiant.on_game_loop('aoc v762 cell observer', function()
      local t = _now()
      for _, sc in pairs(S.scen) do
         if sc.node and sc.destroyed_at == nil then
            local ok, dead = pcall(function() return sc.node._sv.ctx == nil end)
            if ok and dead then sc.destroyed_at = t end
         end
      end
   end)
end

local function _timer_expire(t)
   if t == nil then return nil end
   local ok, v = pcall(function() return t:get_expire_time() end)
   return ok and v or nil
end

function CELL.setup(arg)
   local edge = tostring(arg and arg.edge or 'tier_1_shops')
   local mode = tostring(arg and arg.mode or 'resume')
   local out = { ok_n = 0, edge = edge, mode = mode, err = '' }
   local ok, err = pcall(function()
      _module()._cell_active = true
      local arc = _find_arc(edge)
      out.running_before = arc._sv.running_encounters[edge] ~= nil and 1 or 0
      assert(out.running_before == 0, edge .. ' already running')
      arc:debug_trigger_edge(edge, arc)
      local node = arc._sv.running_encounters[edge]
      assert(node, edge .. ' did not start')
      local script = node._sv.script
      assert(script and script._sv and script._sv.timer, edge .. ' has no wait timer')
      local sc = { arc = arc, node = node, script = script, timer0 = script._sv.timer, deadline = _timer_expire(script._sv.timer),
                   started_at = _now() }
      S.scen[edge] = sc
      _ensure_loop()
      out.deadline = sc.deadline
      out.started_at = sc.started_at
      if mode == 'orphan' then
         -- the stock continue() body itself: a 0-remaining timer replaces `_sv.timer`, the start timer is left behind
         local m = _module()
         local stock_continue = m.orig_continue or script.continue
         stock_continue(script)
         sc.orphan = sc.timer0
         sc.replacement_expire = _timer_expire(script._sv.timer)
         out.replacement_expire = sc.replacement_expire
         out.orphan_kept_as_sv = rawequal(script._sv.timer, sc.timer0) and 1 or 0
      elseif mode == 'resume' then
         out.now = _now()
         stonehearth.town:continue_town('player_1')
         local after = script._sv.timer
         out.same_timer = rawequal(after, sc.timer0) and 1 or 0
         out.after_expire = _timer_expire(after)
      elseif mode == 'paired' then
         out.now = _now()
         stonehearth.town:suspend_town('player_1')
         out.suspended_timer_nil = script._sv.timer == nil and 1 or 0
         stonehearth.town:continue_town('player_1')
         out.after_expire = _timer_expire(script._sv.timer)
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V762CELL setup edge=%s mode=%s ok=%d deadline=%s now=%s err=%s', edge, mode, out.ok_n, tostring(out.deadline), tostring(out.started_at), out.err)
   return out
end

function CELL.retrigger(arg)
   local edge = tostring(arg and arg.edge or 'tier_3_shops')
   local sc = assert(S.scen[edge], 'no scenario ' .. edge)
   local out = { ok_n = 0, edge = edge, err = '' }
   local ok, err = pcall(function()
      out.now = _now()
      out.old_destroyed = sc.node._sv.ctx == nil and 1 or 0
      sc.arc:debug_trigger_edge(edge, sc.arc)
      local node2 = sc.arc._sv.running_encounters[edge]
      out.new_owner = node2 ~= nil and 1 or 0
      out.new_owner_is_old_node = (node2 ~= nil and rawequal(node2, sc.node)) and 1 or 0
      if node2 then
         sc.node2 = node2
         sc.deadline2 = _timer_expire(node2._sv.script and node2._sv.script._sv.timer)
         out.deadline2 = sc.deadline2
      end
      out.orphan_deadline = _timer_expire(sc.orphan)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.state()
   local out = { ok_n = 1, now = _now() }
   for edge, sc in pairs(S.scen) do
      local k = edge:gsub('[^%w]', '_')
      out[k .. '_deadline'] = sc.deadline
      out[k .. '_destroyed_at'] = sc.destroyed_at or -1
      if sc.node2 then
         local ok, alive = pcall(function() return sc.node2._sv.ctx ~= nil end)
         out[k .. '_new_owner_alive'] = (ok and alive) and 1 or 0
         out[k .. '_deadline2'] = sc.deadline2 or -1
      end
   end
   local c = _module().counters
   out.cell_kept, out.cell_stale, out.unknown, out.live, out.faults = c.cell_kept, c.cell_stale, c.unknown, c.live, c.destroy_faults
   out.kept, out.stale, out.delivered = c.kept, c.stale, c.delivered
   return out
end

function CELL.cleanup()
   if S.loop then pcall(function() S.loop:destroy() end); S.loop = nil end
   pcall(function() _module()._cell_active = false end)
   local n = 0
   for _ in pairs(S.scen) do n = n + 1 end
   S.scen = {}
   return { ok_n = 1, scenarios = n }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v762_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 03e9d7c6
