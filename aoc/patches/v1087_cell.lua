--[[
   V-1087 harness fixture (route aoc:drive_v1087 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only, nothing at load). One synchronous RPC.
     run {items}   Two disposable crates with ACE Input components stand beside the landing place. The first is filled
                   to its capacity with disposable logs, the second is empty. `items` disposable logs (default 6) are
                   handed to the LIVE item_io_lib._output_to_inputs with the two Inputs in that order, with no source
                   and no force, as a shop purchase or a harvest hands over its batch. Reported: how many logs each
                   crate holds afterwards, successes and fails, and the notes and skips V-1087 counted for the call.
                   The Input methods are not wrapped to count calls: a wrapper would end the pin the notes rely on.
                   Teardown in the same RPC: every log and both crates destroyed.
   The drive is the same in the control leg (v1087_fix=false): no note and no skip, the same placement.
     empty {items} V-1451 (tools/cells/b1447.ps1): `items` disposable logs (default 6) handed to the LIVE
                   item_io_lib._output_to_inputs with no input at all, as a building torn down far from any bin hands
                   over its materials. Reported: successes, fails and the uri and catalog reads made during the call (a
                   recorder on the catalog service and on each log's get_uri for the length of the call).
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local LOG_URI = 'stonehearth:resources:wood:oak_log'
local CRATE_URI = 'stonehearth:containers:small_crate'

local function CF()
   local m = require 'patches.churn_fixes'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function IO()
   local m = require 'stonehearth_ace.lib.item_io.item_io_lib'   -- not a tail call (see CF)
   return m
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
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

local function empty(arg)
   local want = math.max(2, math.min(40, tonumber(type(arg) == 'table' and arg.items or nil) or 6))
   local churn = CF()
   local io_lib = IO()
   local r = { want = want, c3_live = rawget(io_lib, '_output_to_inputs') == churn._c3_output_to_inputs }
   local made = {}
   local reads, uris = 0, 0
   local cat = stonehearth.catalog
   local own = rawget(cat, 'get_catalog_data')
   local orig = cat.get_catalog_data
   local ok, err = pcall(function()
      local items = {}
      for _ = 1, want do
         local l = radiant.entities.create_entity(LOG_URI, { owner = 'player_1' })
         made[#made + 1] = l
         items[l:get_id()] = l
      end
      cat.get_catalog_data = function(self, ...) reads = reads + 1; return orig(self, ...) end
      local wrapped = {}
      for id, l in pairs(items) do
         wrapped[id] = setmetatable({ get_uri = function() uris = uris + 1; return l:get_uri() end }, { __index = function(_, k)
            local v = l[k]
            if type(v) == 'function' then return function(_, ...) return v(l, ...) end end
            return v
         end })
      end
      local successes, fails = {}, {}
      io_lib._output_to_inputs(wrapped, {}, successes, fails, nil, nil, nil)
      rawset(cat, 'get_catalog_data', own)
      local s, f = 0, 0
      for _ in pairs(successes) do s = s + 1 end
      for _ in pairs(fails) do f = f + 1 end
      r.successes, r.fails = s, f
   end)
   rawset(cat, 'get_catalog_data', own)
   r.catalog_reads, r.uri_reads = reads, uris
   local destroyed = 0
   for i = #made, 1, -1 do
      local e = made[i]
      if pcall(function() if e:is_valid() then radiant.entities.destroy_entity(e) end end) then destroyed = destroyed + 1 end
   end
   r.made, r.destroyed = #made, destroyed
   r.ran = ok
   r.err = ok and '' or tostring(err)
   return r
end

function CELL.drive(cmd, arg)
   if cmd == 'empty' then return empty(arg) end
   assert(cmd == 'run', 'unknown cmd ' .. tostring(cmd))
   local want = math.max(2, math.min(40, tonumber(type(arg) == 'table' and arg.items or nil) or 6))
   local churn = CF()
   local V1087 = churn.v1087
   local io_lib = IO()
   local r = { want = want, c3_live = rawget(io_lib, '_output_to_inputs') == churn._c3_output_to_inputs, notes_on = V1087.on == true }
   local made = {}
   local function entity(uri)
      local e = radiant.entities.create_entity(uri, { owner = 'player_1' })
      made[#made + 1] = e
      return e
   end
   V1087.cell_active = true
   local ok, err = pcall(function()
      local o = _origin()
      local inputs, storages = {}, {}
      for k = 1, 2 do
         local c = entity(CRATE_URI)
         radiant.terrain.place_entity(c, _ground(o, 24 + 3 * k, 24), { force_iconic = false })
         local sc = c:get_component('stonehearth:storage')
         sc:set_filter({})   -- the village's haulers leave these crates alone
         inputs[k] = c:add_component('stonehearth_ace:input')
         storages[k] = sc
      end
      r.capacity = storages[1]:get_capacity()
      for _ = 1, r.capacity do storages[1]:add_item(entity(LOG_URI), true) end
      r.first_full = storages[1]:is_full()
      r.second_room = storages[2]:get_capacity() - storages[2]:num_items()
      -- every item must fit the second crate, so the call ends with no fails whatever the crate's capacity
      want = math.max(2, math.min(want, r.second_room))
      r.want = want
      local items = {}
      for _ = 1, want do
         local l = entity(LOG_URI)
         items[l:get_id()] = l
      end
      local c = V1087.counters
      local noted0, skipped0 = c.noted, c.skipped
      local successes, fails = {}, {}
      io_lib._output_to_inputs(items, inputs, successes, fails, nil, nil, nil)
      r.noted, r.skipped = c.noted - noted0, c.skipped - skipped0
      local s, f = 0, 0
      for _ in pairs(successes) do s = s + 1 end
      for _ in pairs(fails) do f = f + 1 end
      r.successes, r.fails = s, f
      r.first_holds, r.second_holds = storages[1]:num_items(), storages[2]:num_items()
   end)
   V1087.cell_active = nil
   local destroyed = 0
   for i = #made, 1, -1 do
      local e = made[i]
      if pcall(function() if e:is_valid() then radiant.entities.destroy_entity(e) end end) then destroyed = destroyed + 1 end
   end
   r.made, r.destroyed = #made, destroyed
   r.ran = ok
   r.err = ok and '' or tostring(err)
   return r
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 427b32be
