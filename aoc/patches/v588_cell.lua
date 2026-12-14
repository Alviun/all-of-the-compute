--[[
   V-588 fixture cell (route aoc:drive_v588, CLIENT endpoint, via call_handlers/cell_dispatch_handler.lua; gated by
   mods.aoc.drive_rpc; harness only).

   Fixtures are real: player-owned simple wooden chairs created by ACE's own server RPC
   stonehearth_ace:create_buildable_entity beside a citizen and removed with stonehearth:destroy_entity. The world is
   paused through one owned dm pause request so no worker touches a chair while an arm runs.

   The page starts the REAL tool (App.stonehearthClient.boxMove -> stonehearth_ace:box_move). This cell only stands
   in for the mouse: it resolves the arm's own box-move xz selector with a cube over the arm's chairs, and for each
   real item placer it either resolves the placer's location selector with what the placer's filter computes for a
   flat terrain click (no structure, up normal, the chair's own spot, rotation 0) or rejects it as a right click
   does, or holds it so the page can switch tools. Re-armed or foreign selectors are counted, never resolved.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v588_cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local FIXTURE = 'stonehearth:furniture:simple_wooden_chair'
local CLASS = 'stonehearth_ace.call_handlers.resource_call_handler'
local ARMS = {
   A1 = { n = 1 },
   A3 = { n = 3 },
   C1 = { n = 3, cancel_at = 1 },
   C2 = { n = 3, cancel_at = 2 },
   C3 = { n = 3, cancel_at = 3 },
   S2 = { n = 3, hold_at = 2 },
}
local ORDER = { 'A1', 'A3', 'C1', 'C2', 'C3', 'S2' }
local ROW_DZ, ITEM_DX, BASE_DX, BASE_DZ = 5, 3, 8, 6

local fx = { player = nil, anchor = nil, rows = {}, pre = {}, made = {}, by_arm = {}, paused = false, zone = nil }
local cur = nil

local function V()
   local m = require 'patches.v588_boxmove'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function player_id()
   local ok, pid = pcall(function() return _radiant.client.get_player_id() end)
   if ok and type(pid) == 'string' and pid ~= '' then return pid end
   return 'player_1'
end

local function scan(cube)
   return radiant.terrain.get_entities_in_cube(cube) or {}
end

local function zone_cube()
   local a = fx.anchor
   return Cube3(Point3(a.x + BASE_DX - 3, a.y - 8, a.z + BASE_DZ - 3),
                Point3(a.x + BASE_DX + 3 * ITEM_DX + 4, a.y + 9, a.z + BASE_DZ + #ORDER * ROW_DZ + 3))
end

local function is_chair_form(e)
   local ok, uri = pcall(function() return e:get_uri() end)
   return ok and type(uri) == 'string' and (uri == FIXTURE or uri:find('simple_wooden_chair', 1, true) ~= nil)
end

local function counters()
   local c = V().counters
   local out = {}
   for k, v in pairs(c) do out[k] = v end
   return out
end

function CELL.setup()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      fx.player = player_id()
      local anchor = nil
      for _, e in pairs(scan(Cube3(Point3(-256, -64, -256), Point3(256, 128, 256)))) do
         if e and e:is_valid() and e:get_player_id() == fx.player and e:get_component('stonehearth:attributes') then
            anchor = radiant.entities.get_world_grid_location(e)
            if anchor then break end
         end
      end
      assert(anchor, 'no citizen anchor for ' .. tostring(fx.player))
      fx.anchor = anchor
      fx.zone = zone_cube()
      -- everything in the zone before the fixture exists is foreign and never touched
      local foreign_chairs = 0
      for id, e in pairs(scan(fx.zone)) do
         fx.pre[id] = true
         if is_chair_form(e) then foreign_chairs = foreign_chairs + 1 end
      end
      assert(foreign_chairs == 0, 'the fixture zone already holds ' .. foreign_chairs .. ' chair form(s)')
      _radiant.call('stonehearth:dm_pause_game')
      fx.paused = true
      local requested = 0
      for r, name in ipairs(ORDER) do
         fx.rows[name] = { z = anchor.z + BASE_DZ + (r - 1) * ROW_DZ }
         for i = 1, ARMS[name].n do
            local loc = { x = anchor.x + BASE_DX + (i - 1) * ITEM_DX, y = anchor.y, z = fx.rows[name].z }
            _radiant.call('stonehearth_ace:create_buildable_entity', FIXTURE, loc, 0)
            requested = requested + 1
         end
      end
      out.requested = requested
      out.anchor = string.format('%d,%d,%d', anchor.x, anchor.y, anchor.z)
      out.player = fx.player
      out.paused_n = 1
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V588CELL setup ok=%d requested=%s anchor=%s err=%s', out.ok_n, tostring(out.requested), tostring(out.anchor), tostring(out.err))
   return out
end

-- Collects the created chairs (new ids in the zone, the fixture uri, our player) and assigns them to arm rows.
function CELL.state()
   local out = { ok_n = 0, ready_n = 0 }
   local ok, err = pcall(function()
      assert(fx.zone, 'setup has not run')
      for id, e in pairs(scan(fx.zone)) do
         if not fx.pre[id] and not fx.made[id] and e:is_valid() and e:get_uri() == FIXTURE and e:get_player_id() == fx.player then
            local loc = radiant.entities.get_world_grid_location(e)
            local best, bd = nil, math.huge
            for _, name in ipairs(ORDER) do
               local d = math.abs(loc.z - fx.rows[name].z)
               if d < bd then best, bd = name, d end
            end
            fx.made[id] = e
            fx.by_arm[best] = fx.by_arm[best] or {}
            table.insert(fx.by_arm[best], e)
            V().cell_ids[id] = true
         end
      end
      local ready = 1
      for _, name in ipairs(ORDER) do
         local n = fx.by_arm[name] and #fx.by_arm[name] or 0
         out['found_' .. name] = n
         if n ~= ARMS[name].n then ready = 0 end
      end
      out.ready_n = ready
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   return out
end

local function finish_timer(t)
   if t then pcall(function() t:destroy() end) end
end

local function disarm()
   if not cur then return end
   for _, l in ipairs(cur.listeners) do pcall(function() l:destroy() end) end
   for _, t in ipairs(cur.timers) do finish_timer(t) end
   cur.listeners, cur.timers = {}, {}
   V()._cell_active = false
end

local function arm_cube(list)
   local lo, hi = nil, nil
   for _, e in ipairs(list) do
      local p = radiant.entities.get_world_grid_location(e)
      if not lo then
         lo, hi = Point3(p.x, p.y, p.z), Point3(p.x, p.y, p.z)
      else
         lo = Point3(math.min(lo.x, p.x), math.min(lo.y, p.y), math.min(lo.z, p.z))
         hi = Point3(math.max(hi.x, p.x), math.max(hi.y, p.y), math.max(hi.z, p.z))
      end
   end
   return Cube3(Point3(lo.x - 1, lo.y - 1, lo.z - 1), Point3(hi.x + 2, hi.y + 3, hi.z + 2))
end

local function handle_placer()
   if not cur then return end
   local tools = stonehearth.selection and rawget(stonehearth.selection, '_all_tools')
   if type(tools) ~= 'table' then cur.err = 'selection service has no _all_tools'; return end
   local placer = nil
   for t, on in pairs(tools) do
      if on and type(t) == 'table' and rawget(t, 'location_selector') and rawget(t, 'specific_item_to_place') and not cur.handled[t] then
         placer = t
         break
      end
   end
   if not placer then cur.placer_missing = cur.placer_missing + 1; return end
   cur.handled[placer] = true
   cur.placers = cur.placers + 1
   local k = cur.placers
   local item = placer.specific_item_to_place
   local okid, id = pcall(function() return item:get_id() end)
   cur.order[#cur.order + 1] = okid and tostring(id) or '?'
   if okid and not fx.made[id] then cur.foreign_items = cur.foreign_items + 1 end
   local ok, err = pcall(function()
      if cur.plan.cancel_at == k then
         placer.location_selector:reject({ error = 'cancelled via right click' })
         cur.cancels = cur.cancels + 1
         cur.done_n = 1
      elseif cur.plan.hold_at == k then
         cur.holding_n = 1
         cur.done_n = 1
      else
         -- what the placer's own filter leaves for a flat terrain click: no structure, the up normal
         placer.placement_structure = nil
         placer.placement_structure_normal = Point3(0, 1, 0)
         local loc = radiant.entities.get_world_grid_location(item)
         placer.location_selector:resolve(loc, 0)
         cur.placed = cur.placed + 1
         if k == cur.plan.n then cur.done_n = 1 end
      end
   end)
   if not ok then cur.err = tostring(err) end
end

function CELL.arm(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local name = type(arg) == 'table' and arg.arm or nil
      local plan = ARMS[name]
      assert(plan, 'unknown arm ' .. tostring(name))
      local list = fx.by_arm[name]
      assert(list and #list == plan.n, 'fixture for ' .. name .. ' not ready')
      disarm()
      local H = radiant.mods.require(CLASS)
      cur = { name = name, plan = plan, listeners = {}, timers = {}, handled = {}, order = {}, box_seen = 0, rearm_seen = 0,
              other_selectors = 0, placers = 0, placed = 0, cancels = 0, holding_n = 0, done_n = 0, placer_missing = 0,
              foreign_items = 0, err = '', c0 = counters(), cube = arm_cube(list), switched = false }
      cur.listeners[#cur.listeners + 1] = radiant.events.listen(radiant, 'radiant:xz_region_selector:go', function(reason, selector)
         if not cur then return end
         if reason ~= 'box_move' then cur.other_selectors = cur.other_selectors + 1; return end
         cur.box_seen = cur.box_seen + 1
         if cur.box_seen > 1 then
            cur.rearm_seen = cur.rearm_seen + 1   -- left active; the page's deactivate ends it
            return
         end
         local cube = cur.cube
         cur.timers[#cur.timers + 1] = radiant.set_realtime_timer('v588 cell box', 100, function()
            local okr, e2 = pcall(function() selector:resolve(cube, cube.min, Point3(0, 1, 0)) end)
            if not okr then cur.err = tostring(e2) end
         end)
      end)
      cur.listeners[#cur.listeners + 1] = radiant.events.listen(radiant, 'radiant:item_placer:go', function()
         if not cur then return end
         cur.timers[#cur.timers + 1] = radiant.set_realtime_timer('v588 cell placer', 100, handle_placer)
      end)
      V()._cell_active = true
      out.arm = name
      out.items = plan.n   -- never the key `n`: the engine would serialize the reply as an array
      out.fix_live_n = (type(H) == 'table' and rawget(H, '_aoc_v588') == true) and 1 or 0
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   return out
end

function CELL.probe()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(cur, 'no arm')
      out.arm = cur.name
      for _, k in ipairs({ 'box_seen', 'rearm_seen', 'other_selectors', 'placers', 'placed', 'cancels', 'holding_n', 'done_n',
                           'placer_missing', 'foreign_items' }) do
         out[k] = cur[k]
      end
      out.order = table.concat(cur.order, ',')
      out.cell_err = cur.err
      local c = counters()
      for _, k in ipairs({ 'box_calls', 'box_terminals', 'move_calls', 'move_terminals', 'fwd_resolve', 'fwd_reject',
                           'cell_forwards', 'delivered' }) do
         out['d_' .. k] = (c[k] or 0) - (cur.c0[k] or 0)
      end
      out.delivered = c.delivered
      local bp, mp = V().pending()
      out.box_pending, out.move_pending = bp, mp
      out.tool_active_n = stonehearth.selection:is_tool_active() and 1 or 0
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   return out
end

function CELL.disarm()
   disarm()
   return { ok_n = 1, cell_active_n = V()._cell_active and 1 or 0 }
end

function CELL.cleanup()
   local out = { ok_n = 0, destroy_requested = 0 }
   local ok, err = pcall(function()
      disarm()
      cur = nil
      stonehearth.selection:deactivate_all_tools()
      for _, e in pairs(fx.made) do
         if e:is_valid() then
            _radiant.call('stonehearth:destroy_entity', e)
            out.destroy_requested = out.destroy_requested + 1
         end
      end
   end)
   if fx.paused then
      local okr, e2 = pcall(function() _radiant.call('stonehearth:dm_resume_game') end)
      fx.paused = false
      out.resumed_n = okr and 1 or 0
      if not okr then out.resume_err = tostring(e2) end
   end
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   return out
end

-- After cleanup: every chair (and any of its ghost or iconic forms) the fixture made is gone; foreign ids untouched.
function CELL.cleanup_state()
   local out = { ok_n = 0, made_valid = 0, made_total = 0, leftovers = 0, foreign_missing = 0 }
   local ok, err = pcall(function()
      for _, e in pairs(fx.made) do
         out.made_total = out.made_total + 1
         if e:is_valid() then out.made_valid = out.made_valid + 1 end
      end
      local now = scan(fx.zone)
      for id, e in pairs(now) do
         if not fx.pre[id] and is_chair_form(e) then out.leftovers = out.leftovers + 1 end
      end
      for id in pairs(fx.pre) do
         if now[id] == nil then out.foreign_missing = out.foreign_missing + 1 end
      end
      if out.made_valid == 0 then
         for id in pairs(fx.made) do V().cell_ids[id] = nil end
      end
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V588CELL cleanup made=%d valid=%d leftovers=%d foreign_missing=%d err=%s', out.made_total, out.made_valid, out.leftovers, out.foreign_missing, tostring(out.err))
   return out
end

function CELL.counters()
   local H = radiant.mods.require(CLASS)
   local out = counters()
   out.ok_n = 1
   out.fix_live_n = (type(H) == 'table' and rawget(H, '_aoc_v588') == true) and 1 or 0
   return out
end

-- Delivery fixture (tools/cells/v588deliver.ps1, default composition). The chairs, the pause and the mouse stand-in
-- are the arms' own, but the module's cell flag stays DOWN and no chair enters the product's cell_ids, so the product
-- books the chain as a real outcome. One row of DELIVER_N chairs, every placer resolved (the A3 shape). probe, disarm,
-- cleanup, cleanup_state and counters above serve the delivery unchanged.
local DELIVER_N = 3
local DELIVER_PLAN = { n = DELIVER_N }

local function fix_live()
   local H = radiant.mods.require(CLASS)
   return (type(H) == 'table' and rawget(H, '_aoc_v588') == true) and 1 or 0
end

-- fixture chairs the product would treat as cell entities (0 for a delivery)
local function cell_marked()
   local k = 0
   for id in pairs(fx.made) do
      if V().cell_ids[id] then k = k + 1 end
   end
   return k
end

function CELL.deliver_setup()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.zone == nil and cur == nil, 'the fixture state is already in use (the delivery needs its own boot)')
      fx.player = player_id()
      local anchor = nil
      for _, e in pairs(scan(Cube3(Point3(-256, -64, -256), Point3(256, 128, 256)))) do
         if e and e:is_valid() and e:get_player_id() == fx.player and e:get_component('stonehearth:attributes') then
            anchor = radiant.entities.get_world_grid_location(e)
            if anchor then break end
         end
      end
      assert(anchor, 'no citizen anchor for ' .. tostring(fx.player))
      fx.anchor = anchor
      local z = anchor.z + BASE_DZ
      fx.zone = Cube3(Point3(anchor.x + BASE_DX - 3, anchor.y - 8, z - 3),
                      Point3(anchor.x + BASE_DX + DELIVER_N * ITEM_DX + 4, anchor.y + 9, z + ROW_DZ + 3))
      -- everything in the zone before the fixture exists is foreign and never touched
      local foreign_chairs = 0
      for id, e in pairs(scan(fx.zone)) do
         fx.pre[id] = true
         if is_chair_form(e) then foreign_chairs = foreign_chairs + 1 end
      end
      assert(foreign_chairs == 0, 'the delivery zone already holds ' .. foreign_chairs .. ' chair form(s)')
      _radiant.call('stonehearth:dm_pause_game')
      fx.paused = true
      for i = 1, DELIVER_N do
         local loc = { x = anchor.x + BASE_DX + (i - 1) * ITEM_DX, y = anchor.y, z = z }
         _radiant.call('stonehearth_ace:create_buildable_entity', FIXTURE, loc, 0)
      end
      out.requested = DELIVER_N
      out.anchor = string.format('%d,%d,%d', anchor.x, anchor.y, anchor.z)
      out.player = fx.player
      out.paused_n = 1
      out.fix_live_n = fix_live()
      out.cell_active_n = V()._cell_active and 1 or 0
      out.delivered0 = V().counters.delivered
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V588CELL deliver_setup ok=%d requested=%s anchor=%s err=%s', out.ok_n, tostring(out.requested), tostring(out.anchor), tostring(out.err))
   return out
end

-- Collects the delivery chairs (new ids in the zone, the fixture uri, our player); never adds them to cell_ids.
function CELL.deliver_state()
   local out = { ok_n = 0, ready_n = 0 }
   local ok, err = pcall(function()
      assert(fx.zone and fx.paused, 'deliver_setup has not run')
      fx.by_arm.D = fx.by_arm.D or {}
      for id, e in pairs(scan(fx.zone)) do
         if not fx.pre[id] and not fx.made[id] and e:is_valid() and e:get_uri() == FIXTURE and e:get_player_id() == fx.player then
            fx.made[id] = e
            table.insert(fx.by_arm.D, e)
         end
      end
      local ids = {}
      for _, e in ipairs(fx.by_arm.D) do ids[#ids + 1] = tostring(e:get_id()) end
      out.found = #fx.by_arm.D
      out.ids = table.concat(ids, ',')
      out.ready_n = (out.found == DELIVER_N) and 1 or 0
      out.cell_marked = cell_marked()
      out.cell_active_n = V()._cell_active and 1 or 0
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   return out
end

-- CELL.arm's mouse stand-in over the delivery row; unlike CELL.arm it never raises the cell flag.
function CELL.deliver_arm()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local list = fx.by_arm.D
      assert(list and #list == DELIVER_N, 'the delivery fixture is not ready')
      disarm()
      cur = { name = 'D', plan = DELIVER_PLAN, listeners = {}, timers = {}, handled = {}, order = {}, box_seen = 0, rearm_seen = 0,
              other_selectors = 0, placers = 0, placed = 0, cancels = 0, holding_n = 0, done_n = 0, placer_missing = 0,
              foreign_items = 0, err = '', c0 = counters(), cube = arm_cube(list) }
      -- the two listeners are CELL.arm's, unchanged
      cur.listeners[#cur.listeners + 1] = radiant.events.listen(radiant, 'radiant:xz_region_selector:go', function(reason, selector)
         if not cur then return end
         if reason ~= 'box_move' then cur.other_selectors = cur.other_selectors + 1; return end
         cur.box_seen = cur.box_seen + 1
         if cur.box_seen > 1 then
            cur.rearm_seen = cur.rearm_seen + 1   -- left active; the page's deactivate ends it
            return
         end
         local cube = cur.cube
         cur.timers[#cur.timers + 1] = radiant.set_realtime_timer('v588 cell box', 100, function()
            local okr, e2 = pcall(function() selector:resolve(cube, cube.min, Point3(0, 1, 0)) end)
            if not okr then cur.err = tostring(e2) end
         end)
      end)
      cur.listeners[#cur.listeners + 1] = radiant.events.listen(radiant, 'radiant:item_placer:go', function()
         if not cur then return end
         cur.timers[#cur.timers + 1] = radiant.set_realtime_timer('v588 cell placer', 100, handle_placer)
      end)
      out.arm = 'D'
      out.items = DELIVER_N   -- never the key `n`: the engine would serialize the reply as an array
      out.fix_live_n = fix_live()
      out.cell_active_n = V()._cell_active and 1 or 0
      out.cell_marked = cell_marked()
      out.tool_active_n = stonehearth.selection:is_tool_active() and 1 or 0
      out.delivered0 = V().counters.delivered
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v588_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c0399796
