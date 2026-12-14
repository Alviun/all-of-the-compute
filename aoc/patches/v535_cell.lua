--[[
   V-535 harness fixture (route aoc:drive_v535 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   SERVER endpoint; harness only).

   run: one synchronous RPC. Disposable oak logs near the landing location; FilteredTrace objects made by the real
   producers on them: radiant.entities.trace_grid_location (two logs) and player_1's Inventory:trace_gold. Every
   dispatch is driven through the native trace's own push_object_state, so the real on_changed callback runs without
   a game loop. The objects are marked _aoc_v535_cell; census is on only for the RPC.
     I   identity: the producers' objects are instances of the class radiant.mods.require('radiant.modules.filtered_trace')
         returns (the host cache identity the product patches) and, in the fix leg, certified on construction
     E   entity trace: push (unchanged grid location -> filtered out), move + push (delivered, the new location),
         push (filtered out), turn + push (filtered out): the callback argument sequence
     G   gold trace: push (first count delivered, 0 included), push (filtered out)
     F   a FilteredTrace on a real mob trace with a two-return filter: the original __init; two arguments per push
     A   allocation: N filtered-out pushes with the GC stopped on a certified object and, in the fix leg, on a twin
         the cell builds through the captured original __init (class slot swapped back for that one constructor
         call and restored before anything else runs); bytes per push recorded for both
   Teardown (same RPC): every trace destroyed, every log destroyed, census off, the class slot verified.
   Replies carry numbers and strings only, never the key `n`.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v535_cell'))
local Point3 = _radiant.csg.Point3
local PLAYER = 'player_1'
local FT_MOD = 'radiant.modules.filtered_trace'
local LOG_URI = 'stonehearth:resources:wood:oak_log'
local PUSHES = 200

local function V()
   local m = require 'patches.v535_filteredtrace'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town(PLAYER)
      o = t and t:get_landing_location()
   end)
   assert(o, 'no landing location')
   return o
end

local function _ground(o, dx, dz)
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

local function _valid(e) return e ~= nil and e:is_valid() end
local function _fmt(v)
   if type(v) == 'userdata' and v.x ~= nil then return string.format('%d,%d,%d', v.x, v.y, v.z) end
   return tostring(v)
end

local function _counters(out, suffix)
   local c = V().counters
   for _, k in ipairs({ 'certified', 'stock_unknown', 'stock_mp', 'dispatch', 'filtered_out', 'delivered_n', 'cell_dispatch',
                        'cell_filtered_out', 'delivered' }) do
      out['c_' .. k .. suffix] = c[k]
   end
end

local function _recorder(seq)
   return function(...)
      local n = select('#', ...)
      local parts = {}
      for i = 1, n do parts[i] = _fmt((select(i, ...))) end
      seq[#seq + 1] = n .. ':' .. table.concat(parts, ',')
   end
end

local function _bytes_per_push(ft)
   collectgarbage('collect')
   collectgarbage('stop')
   local k0 = collectgarbage('count')
   for _ = 1, PUSHES do ft:push_object_state() end
   local k1 = collectgarbage('count')
   collectgarbage('restart')
   return math.floor((k1 - k0) * 1024 / PUSHES + 0.5)
end

function CELL.run()
   local out = { ok_n = 0, err = '', cleanup_err = '' }
   local owned, traces = {}, {}
   local M = V()
   local FT = radiant.mods.require(FT_MOD)
   local slot0 = FT and rawget(FT, '__init')
   local ok, err = pcall(function()
      assert(type(FT) == 'table', 'FilteredTrace module missing')
      local installed = rawget(FT, '_aoc_v535') == true and M.orig_init ~= nil
      out.wrapped_n = installed and 1 or 0
      out.replica_n = rawequal(rawget(FT, '__init'), M.init) and 1 or 0
      local stock_init = installed and M.orig_init or rawget(FT, '__init')
      out.stock_pin_n = (M.body_hash(stock_init) == M.PINS.init[4]) and 1 or 0
      _counters(out, '0')
      if installed then M.set_census(true) end
      local o = _origin()
      local function mklog(dx, dz)
         local e = radiant.entities.create_entity(LOG_URI, { owner = PLAYER })
         owned[#owned + 1] = e
         radiant.terrain.place_entity(e, _ground(o, dx, dz))
         return e
      end

      -- I + E: the server producer on a real log
      local e1 = mklog(9, -9)
      local c0 = M.counters.certified
      local ft = radiant.entities.trace_grid_location(e1, 'v535 cell entity')
      traces[#traces + 1] = ft
      ft._aoc_v535_cell = true
      out.e_class_n = (getmetatable(ft) == FT) and 1 or 0
      out.e_certified = M.counters.certified - c0
      local eseq = {}
      ft:on_changed(_recorder(eseq))
      ft:push_object_state()                                   -- unchanged since construction: filtered out
      radiant.entities.move_to(e1, _ground(o, 10, -9))
      ft:push_object_state()                                   -- delivered: the new grid location
      ft:push_object_state()                                   -- filtered out
      radiant.entities.turn_to(e1, 90)
      ft:push_object_state()                                   -- facing only: filtered out
      out.e_seq = table.concat(eseq, ';')
      out.e_expect = '1:' .. _fmt(radiant.entities.get_world_grid_location(e1))

      -- G: player_1's gold
      local inv = stonehearth.inventory:get_inventory(PLAYER)
      local c1 = M.counters.certified
      local gt = inv:trace_gold('v535 cell gold')
      traces[#traces + 1] = gt
      gt._aoc_v535_cell = true
      out.g_class_n = (getmetatable(gt) == FT) and 1 or 0
      out.g_certified = M.counters.certified - c1
      local gseq = {}
      gt:on_changed(_recorder(gseq))
      gt:push_object_state()                                   -- first count (0 included): delivered
      gt:push_object_state()                                   -- unchanged: filtered out
      out.g_seq = table.concat(gseq, ';')
      out.g_expect = '1:' .. tostring(inv:get_gold_count())

      -- F: a foreign two-return filter on a real mob trace
      local e2 = mklog(9, -12)
      local u0 = M.counters.stock_unknown
      local ff = FT(e2:add_component('mob'):trace_transform('v535 cell foreign'), function() return 'a', 'b' end)
      traces[#traces + 1] = ff
      ff._aoc_v535_cell = true
      local fseq = {}
      ff:on_changed(_recorder(fseq))
      ff:push_object_state()
      out.f_seq = table.concat(fseq, ';')
      out.f_unknown = M.counters.stock_unknown - u0
      _counters(out, 'm')

      -- A: allocation per filtered-out push
      local e3 = mklog(12, -12)
      local fa = radiant.entities.trace_grid_location(e3, 'v535 cell alloc')
      traces[#traces + 1] = fa
      fa._aoc_v535_cell = true
      fa:on_changed(function() end)
      fa:push_object_state()
      if installed then M.set_census(false) end                -- the quiet body, as in normal play after the receipt
      out.a_bytes = _bytes_per_push(fa)
      if installed then
         local e4 = mklog(12, -15)
         FT.__init = M.orig_init
         local okT, twin = pcall(radiant.entities.trace_grid_location, e4, 'v535 cell stock twin')
         FT.__init = M.init
         assert(okT, twin)
         traces[#traces + 1] = twin
         twin._aoc_v535_cell = true
         twin:on_changed(function() end)
         twin:push_object_state()
         out.a_twin_bytes = _bytes_per_push(twin)
         out.a_receipt_before = M.counters.delivered
      end
      _counters(out, '1')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   pcall(function() M.set_census(false) end)
   -- teardown
   for _, t in ipairs(traces) do
      local okD, errD = pcall(function() t:destroy() end)
      if not okD then out.cleanup_err = out.cleanup_err .. tostring(errD) .. ';' end
   end
   local left = 0
   for _, e in ipairs(owned) do
      local okD, errD = pcall(function() if _valid(e) then radiant.entities.destroy_entity(e) end end)
      if not okD then out.cleanup_err = out.cleanup_err .. tostring(errD) .. ';' end
   end
   for _, e in ipairs(owned) do if _valid(e) then left = left + 1 end end
   out.fixture_total = #owned
   out.fixture_left = left
   out.slot_kept_n = (FT ~= nil and rawequal(rawget(FT, '__init'), slot0)) and 1 or 0
   log:always('V535CELL run ok=%d wrapped=%d e=[%s] g=[%s] f=[%s] bytes=%s twin=%s err=%s', out.ok_n, out.wrapped_n or -1, tostring(out.e_seq),
      tostring(out.g_seq), tostring(out.f_seq), tostring(out.a_bytes), tostring(out.a_twin_bytes), out.err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v535_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 176b0ba7
