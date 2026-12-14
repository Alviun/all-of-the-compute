--[[
   V-503 (gate v503_fix, default ON, SP-only via lib.mp_gate; kill switch
   mods.aoc.v503_fix=false).

   Stock Campaign:destroy_campaign (services/server/game_master/controllers/
   campaign.lua:133-154) walks `arc._sv.child_nodes` with ipairs while
   game_master_lib.destroy_tree (lib/game_master/game_master_lib.lua:138-142)
   table.remove()s the visited child from that same list. Every second
   direct child is skipped: ten children give five destroy calls. Orc OldKhan
   wait_to_start creates three direct children; the second one owns a daily
   requirements timer. Reached through host transfer/remove
   (PlayerService -> GameMasterService.remove_game_master -> GameMaster.destroy
   -> CampaignCategoryManager.destroy -> Campaign.destroy).

   Form: exact replica of :133-154 whose ONLY change is iterating a shallow
   copy of the original child references in the same order, with the same
   destroy_tree call. Backwards iteration would change destroy order and is
   not used.
]]

local V503 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v503'))
local _installed = false
local _c = { destroys = 0, children = 0, would_skip = 0, skipped_not_member = 0, cell_beyond = 0, delivered = 0, err = 0 }
V503.counters = _c
-- G-849: the synthetic arms below run the replica under this flag (cell_beyond, never the receipt).
V503._cell_active = false

local function _install()
   local Campaign = radiant.mods.require('stonehearth.services.server.game_master.controllers.campaign')
   assert(type(Campaign) == 'table', 'Campaign missing')
   assert(rawget(Campaign, '_aoc_v503') == nil, 'already patched')
   local old = Campaign.destroy_campaign
   assert(type(old) == 'function', 'destroy_campaign missing')
   local d = debug.getinfo(old, 'S')
   assert((tostring(d.short_src):gsub('\\', '/')):find('controllers/campaign', 1, true)
      and d.linedefined == 133 and d.lastlinedefined == 154,
      'body drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local game_master_lib = radiant.mods.require('stonehearth.lib.game_master.game_master_lib')
   assert(type(game_master_lib) == 'table' and type(game_master_lib.destroy_tree) == 'function',
      'game_master_lib.destroy_tree missing')
   -- G-996: the recursion the replica relies on is certified by file and span, not only by type
   local dt = debug.getinfo(game_master_lib.destroy_tree, 'S')
   local dsrc = (tostring(dt.short_src):gsub('\\', '/'))
   assert(dsrc:find('game_master_lib', 1, true) and dt.linedefined == 93 and dt.lastlinedefined == 148,
      'destroy_tree drifted: ' .. dsrc .. ':' .. tostring(dt.linedefined) .. '-' .. tostring(dt.lastlinedefined))
   local MPG = require 'lib.mp_gate'
   Campaign._aoc_v503 = true
   Campaign._aoc_v503_old = old
   V503._destroy_tree = function(...) return game_master_lib.destroy_tree(...) end

   -- Exact replica of :133-154; the changes are the snapshot walked instead of the list destroy_tree mutates and the
   -- contract's per-child guard (G-996): before each call the child's own ctx must still name it
   -- (ctx._sv.node == child) and it must still be a member of this arc, so a sibling an earlier destructor already
   -- tore down is never destroyed again.
   Campaign.destroy_campaign = function(self)
      if MPG.latched() then return old(self) end   -- SP-only
      _c.destroys = _c.destroys + 1
      local cell = V503._cell_active == true
      local arcs = self._sv._nodelists
      if arcs and next(arcs) then
         for key,_ in pairs(arcs) do
            local arc = self._sv[key]
            if arc then
               local child_nodes = arc._sv.child_nodes or {}
               local snapshot = {}
               for i, node in ipairs(child_nodes) do snapshot[i] = node end
               local destroyed = 0
               for _, node in ipairs(snapshot) do
                  _c.children = _c.children + 1
                  local ctx = node._sv.ctx
                  local name = node._sv.node_name
                  local member = false
                  for _, n in ipairs(arc._sv.child_nodes or {}) do
                     if n == node then member = true; break end
                  end
                  local own = ctx and ctx._sv and ctx._sv.node == node
                  if ctx and name and own and member then
                     V503._destroy_tree(name, true, ctx)
                     destroyed = destroyed + 1
                  elseif ctx and name then
                     _c.skipped_not_member = _c.skipped_not_member + 1
                  end
               end
               -- Stock reaches ceil(n/2) direct children; the receipt follows the completed loop and only when this
               -- arc lost more children than the shipped walk would have destroyed.
               local stock_reach = math.ceil(#snapshot / 2)
               if destroyed > stock_reach then
                  if cell then
                     _c.cell_beyond = _c.cell_beyond + (destroyed - stock_reach)
                  else
                     _c.would_skip = _c.would_skip + (destroyed - stock_reach)
                     if _c.delivered == 0 then
                        _c.delivered = 1
                        log:always('V503 DELIVERED #1 campaign teardown destroyed %d of %d direct children (the shipped walk reaches %d)', destroyed, #snapshot, stock_reach)
                     end
                  end
               end
               arc._sv.ctx = nil
            end
            self._sv[key] = nil
         end
         self._sv.ctx = nil
         return true
      end
   end
end

-- V503CELL (gate v503_cell): synthetic campaign with N children where the
-- destroy_tree seam removes the visited child like game_master_lib does.
local function _run_cell()
   local Campaign = radiant.mods.require('stonehearth.services.server.game_master.controllers.campaign')
   assert(rawget(Campaign, '_aoc_v503') == true, 'cell requires the fix installed')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local saved = V503._destroy_tree
   local d0 = _c.delivered
   V503._cell_active = true
   local ok, err = pcall(function()
      local function mk(n)
         local arc = { _sv = { child_nodes = {}, ctx = {} } }
         for i = 1, n do
            -- the real node_ctx carries its own node (node_context.lua:31-52)
            local child = { _sv = { node_name = 'child' .. i } }
            child._sv.ctx = { parent_node = arc, _sv = { node = child } }
            arc._sv.child_nodes[i] = child
         end
         local self_ = setmetatable({ _sv = { _nodelists = { arc1 = true }, arc1 = arc, ctx = {} } }, { __index = Campaign })
         return self_, arc
      end
      local destroyed = {}
      V503._destroy_tree = function(name, destroy_root, ctx)
         destroyed[#destroyed + 1] = name
         -- game_master_lib.lua:138-142 parity: remove the visited child from its parent list.
         local list = ctx.parent_node._sv.child_nodes
         for i = 1, #list do
            if list[i]._sv.node_name == name then table.remove(list, i); break end
         end
      end
      for _, n in ipairs({ 0, 1, 2, 3, 4, 5, 10 }) do
         destroyed = {}
         local s, arc = mk(n)
         local r = s:destroy_campaign()
         check(#destroyed == n, string.format('arm n=%d: alla %d barn förstörda (fick %d)', n, n, #destroyed))
         local ordered = true
         for i = 1, #destroyed do if destroyed[i] ~= 'child' .. i then ordered = false end end
         check(ordered, string.format('arm n=%d: destroyordning bevarad', n))
         check(r == true and s._sv.arc1 == nil and s._sv.ctx == nil and arc._sv.ctx == nil, string.format('arm n=%d: arc/ctx nollade som stock', n))
      end
      -- Control: the saved stock body skips every second child (10 -> 5).
      destroyed = {}
      local s10 = mk(10)
      -- Stock calls game_master_lib.destroy_tree directly; emulate its list mutation on the real lib seam.
      local gml = radiant.mods.require('stonehearth.lib.game_master.game_master_lib')
      local real_dt = gml.destroy_tree
      gml.destroy_tree = V503._destroy_tree
      local okc = pcall(function() Campaign._aoc_v503_old(s10) end)
      gml.destroy_tree = real_dt
      check(okc and #destroyed == 5, string.format('control: stock body destroys 5 of 10 (fick %d)', #destroyed))
      -- G-996 guard: a sibling an earlier destructor already tore down is not destroyed again
      destroyed = {}
      local s3, arc3 = mk(3)
      local sib = arc3._sv.child_nodes[2]
      local base_dt = V503._destroy_tree
      V503._destroy_tree = function(name, destroy_root, ctx)
         base_dt(name, destroy_root, ctx)
         if name == 'child1' then
            local list = arc3._sv.child_nodes
            for i = 1, #list do if list[i] == sib then table.remove(list, i); break end end
         end
      end
      local sk0 = _c.skipped_not_member
      s3:destroy_campaign()
      V503._destroy_tree = base_dt
      check(#destroyed == 2 and destroyed[1] == 'child1' and destroyed[2] == 'child3' and _c.skipped_not_member == sk0 + 1,
         'guard: a sibling torn down by an earlier destructor is skipped (child1, child3)')
      -- G-996 guard: a child whose ctx names another node is skipped
      destroyed = {}
      local s4, arc4 = mk(3)
      arc4._sv.child_nodes[2]._sv.ctx._sv.node = {}
      local sk1 = _c.skipped_not_member
      s4:destroy_campaign()
      check(#destroyed == 2 and destroyed[2] == 'child3' and _c.skipped_not_member == sk1 + 1, 'guard: a foreign ctx.node is skipped')
   end)
   V503._cell_active = false
   check(_c.delivered == d0, 'cell traffic never books the receipt (cell_beyond only)')
   V503._destroy_tree = saved
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V503CELL %s arms=11%s', #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

V503._run_cell = _run_cell   -- exposed for the offline test

function V503.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v503_fix', true) ~= true then
      log:always('PATCH v503_fix SKIPPED (kill switch mods.aoc.v503_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v503_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v503_fix INSTALLED (campaign teardown walks a snapshot of its direct children; destroy order unchanged)')
   pcall(function() require('lib.perf_counters').register('v503', _c) end)
   local want_cell = radiant.util.get_config('v503_cell', false)
   if want_cell == true or want_cell == 'true' then
      local fired = false
      local function arm() if fired then return end; fired = true; local okc, errc = pcall(_run_cell); if not okc then log:always('V503CELL FAIL err=%s', tostring(errc)) end end
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
   end
end

return V503
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5aa386a9
