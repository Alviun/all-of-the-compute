--[[
   V-599 real carrier on demand (route aoc:drive_v599 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). A real village worker's real ItemFinderComponent (R130) runs a real native item
   finder search for real logs, retained by a first subscription until it has found items (the cached state). Then the
   live FindBestReachableEntityByType class -- ACE's shipped start_thinking in the control leg, V-599's owned
   registration in the fix leg -- is started on a disposable action instance with a stub ai and the SAME filter and
   location, so its delayed registration joins the retained search and add_found_cb replays the cached item
   synchronously. Shipped order: the replay reaches _set_result while _if is still nil and no think output appears.
   Fix: the handle is bound first and the output is published exactly once. The action is stopped and the retained
   subscription destroyed again; callback balance is read back from the live search.
     keep{}      start the retaining subscription on the first citizen at its own location
     keep_state  items the retaining subscription has seen
     start{}     start the FindBest action (same filter/location) and let its delayed registration run
     state       outputs, utilities, _if, V-599 counters, live subscriber counts
     cleanup     stop the action, destroy the retaining subscription
]]

local CELL = {}
local FB_PATH = 'stonehearth.ai.actions.find_best_reachable_entity_by_type'
local fx = {}

local function _module()
   -- a real Lua frame around the relative require (no pcall(require, ...), no tail call)
   local ok, V = pcall(function()
      local m = require('patches.v599_handoff')
      return m
   end)
   return ok and type(V) == 'table' and V or nil
end

local function _worker()
   for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
      if c and c:is_valid() then return c end
   end
   error('no player_1 citizen')
end

local function _is_log(e)
   local ok, uri = pcall(function() return e:get_uri() end)
   return ok and type(uri) == 'string' and uri:find('log', 1, true) ~= nil and uri:find('resources', 1, true) ~= nil
end

-- subscriptions on THIS cell's search key only (the worker's own AI keeps other searches under other filters)
local function _subscribers()
   local n = 0
   pcall(function()
      local finder = fx.worker:add_component('stonehearth:item_finder')
      local locs = (finder._sperf_searches or {})[fx.filter] or {}
      do for _, flags in pairs(locs) do for _, search in pairs(flags) do
         for _ in pairs(search._found_cbs) do n = n + 1 end
         for _ in pairs(search._exhausted_cbs) do n = n + 1 end
         for _ in pairs(search._reappraise_cbs) do n = n + 1 end
      end end end
   end)
   return n
end

-- G-984: _already_found markers on this cell's key whose callback the search no longer holds, and live found callbacks
local function _markers()
   local orphan, live = 0, 0
   local ok = pcall(function()
      local finder = fx.worker:add_component('stonehearth:item_finder')
      local locs = (finder._sperf_searches or {})[fx.filter] or {}
      do for _, flags in pairs(locs) do for _, search in pairs(flags) do
         for cb in pairs(search._already_found) do if search._found_cbs[cb] == nil then orphan = orphan + 1 end end
         for _ in pairs(search._found_cbs) do live = live + 1 end
      end end end
   end)
   if not ok then return -1, -1 end
   return orphan, live
end

function CELL.keep(arg)
   assert(fx.keep == nil, 'already keeping')
   fx.worker = _worker()
   fx.location = radiant.entities.get_world_grid_location(fx.worker)
   fx.filter = function(e) return _is_log(e) end
   fx.seen = 0
   fx.keep = fx.worker:add_component('stonehearth:item_finder'):find_reachable_entity_type(fx.location, fx.filter,
      function(item)
         fx.seen = fx.seen + 1
         return false   -- keep searching: the search keeps its found items cached
      end, { description = 'v599 cell keeper', should_sort = false })
   return { worker = tostring(fx.worker), location = tostring(fx.location) }
end

function CELL.keep_state(arg)
   return { seen = fx.seen or 0, subscribers = _subscribers() }
end

function CELL.start(arg)
   assert(fx.keep ~= nil, 'keep first')
   assert(fx.action == nil, 'already started')
   local FB = radiant.mods.require(FB_PATH)
   local V = _module()
   fx.outputs, fx.utilities, fx.cleared = 0, 0, 0
   local before = {}
   if V and V.counters then for k, v in pairs(V.counters) do before[k] = v end end
   fx.before = before
   local action = FB()
   fx.action = action
   if V then V._cell_actions[action] = true end
   fx.stop_on_output = arg ~= nil and arg.stop_on_output == true
   fx.stopped_in_output = 0
   fx.ai = { CURRENT = { location = fx.location, self_reserved = {} },
      set_think_output = function(_, o)
         fx.outputs = fx.outputs + 1; fx.last_item = o and o.item
         -- G-984 carrier: the consumer stops the action synchronously inside the published output
         if fx.stop_on_output and fx.stopped_in_output == 0 then
            fx.stopped_in_output = 1
            fx.action:stop_thinking(fx.ai, fx.worker, fx.args)
         end
      end,
      clear_think_output = function() fx.cleared = fx.cleared + 1 end,
      set_utility = function() fx.utilities = fx.utilities + 1 end,
      set_debug_progress = function() end }
   -- the keeper's search key: same filter function, same location, flags 'ls' (ignore_leases false, should_sort false)
   fx.args = { filter_fn = fx.filter, rating_fn = function() return 1 end, description = 'v599 cell find best',
      ignore_leases = false, max_items_to_examine = 200, owner_player_id = 'player_1' }
   -- capture the action's one-game-loop deferral and run it here, inside this RPC: the outputs read right after it are
   -- exactly what the registration's synchronous replay published (no later exhaustion in between)
   local real_once = radiant.on_game_loop_once
   local captured
   radiant.on_game_loop_once = function(name, cb)
      captured = cb
      return { destroy = function() end }
   end
   local okS, errS = pcall(function() action:start_thinking(fx.ai, fx.worker, fx.args) end)
   radiant.on_game_loop_once = real_once
   assert(okS, 'start_thinking failed: ' .. tostring(errS))
   assert(captured ~= nil, 'no deferred registration captured')
   captured()
   fx.outputs_sync = fx.outputs
   fx.cleared_sync = fx.cleared
   return { started = true, seen_at_start = fx.seen or 0, outputs_sync = fx.outputs_sync, cleared_sync = fx.cleared_sync,
      has_if_sync = action._if ~= nil }
end

function CELL.state(arg)
   local out = { outputs = fx.outputs or 0, outputs_sync = fx.outputs_sync or 0, utilities = fx.utilities or 0, cleared = fx.cleared or 0,
      has_if = fx.action ~= nil and fx.action._if ~= nil, seen = fx.seen or 0, subscribers = _subscribers(),
      last_is_log = fx.last_item ~= nil and _is_log(fx.last_item) or false }
   local V = _module()
   out.v599_module = V ~= nil
   if V and V.counters then
      for k, v in pairs(V.counters) do out['v599_' .. k] = v; out['d_' .. k] = v - ((fx.before or {})[k] or 0) end
   end
   return out
end

function CELL.cleanup(arg)
   local stopped, destroyed = false, false
   local orphan, live, gen_left = -1, -1, -1   -- -1: not read
   if fx.action then
      stopped = pcall(function() fx.action:stop_thinking(fx.ai, fx.worker, fx.args) end)
      -- G-984: read after the stop and BEFORE the keeper's destroy, which would hide an orphan
      orphan, live = _markers()
      local V = _module()
      if V and V._gen then gen_left = V._gen[fx.action] ~= nil and 1 or 0 end
      fx.action = nil
   end
   if fx.keep then
      destroyed = pcall(function() fx.keep:destroy() end)
      fx.keep = nil
   end
   local left = _subscribers()
   return { stopped = stopped, keep_destroyed = destroyed, subscribers_left = left, orphan_markers = orphan, live_found = live,
      gen_entry_left = gen_left, stopped_in_output = fx.stopped_in_output or 0 }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v599_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e2d2b8ef
