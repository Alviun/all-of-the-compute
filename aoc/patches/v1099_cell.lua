--[[
   V-1099 harness fixture (route aoc:drive_v1099 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only, nothing at load). One synchronous RPC that writes nothing to the world.
     run {rounds}   On a player's real crafter info controller every formatted recipe's ingredient list is priced by
                    ACE's own _get_recipe_cost and by the shipped replica with one build's memo. Per recipe the two
                    answers and the cost the real build stored at load must be equal. Both arms are timed over the
                    whole corpus, `rounds` times in A B B A order (default 5); the fastest pass of each arm is
                    reported. The memo is a plain field on the controller, set for the replica's pass and removed
                    before the reply, exactly as the wrapper around _create_maps does.
   The drive runs the same in the control leg (v1099_fix=false): ACE's function is then the class's own, and the
   replica is called directly.
]]

local CELL = {}
local CIC_PATH = 'stonehearth_ace.services.server.crafter_info.crafter_info_controller'

local function V()
   local m = require 'patches.v789_crafteralias'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function clock()
   local c = require 'lib.clock_us'   -- not a tail call (see V)
   return c.now_us
end

function CELL.drive(cmd, arg)
   assert(cmd == 'run', 'unknown cmd ' .. tostring(cmd))
   local rounds = math.max(1, math.min(50, tonumber(type(arg) == 'table' and arg.rounds or nil) or 5))
   local player_id = type(arg) == 'table' and type(arg.player) == 'string' and arg.player or 'player_1'
   local V789 = V()
   local now_us = clock()
   local CIC = radiant.mods.require(CIC_PATH)
   local replica = V789._recipe_cost
   local installed = rawget(CIC, '_get_recipe_cost') == replica
   local ace = V789._orig_cost or rawget(CIC, '_get_recipe_cost')
   assert(type(ace) == 'function' and ace ~= replica, 'ACE\'s cost function is not reachable')
   local ctrl = stonehearth_ace.crafter_info:get_crafter_info(player_id)
   assert(type(ctrl) == 'table' and type(ctrl._formatted_recipes) == 'table', 'no crafter info for ' .. player_id)
   assert(rawget(ctrl, '_aoc_v1099_memo') == nil, 'a build is running')

   -- the corpus: each formatted recipe's ingredient list is what _format_recipe handed to _get_recipe_cost
   local lists, stored = {}, {}
   local material_refs, uri_refs, sets = 0, 0, {}
   for _, f in pairs(ctrl._formatted_recipes) do
      if type(f) == 'table' and type(f.ingredients) == 'table' then
         lists[#lists + 1] = f.ingredients
         stored[#stored + 1] = f.cost
         for _, ing in pairs(f.ingredients) do
            if ing.kind == 'material' then
               material_refs = material_refs + 1
               sets[stonehearth_ace.crafter_info:get_uris(ing.material)] = true
            else
               uri_refs = uri_refs + 1
            end
         end
      end
   end
   local set_count, set_uris = 0, 0
   for s in pairs(sets) do
      set_count = set_count + 1
      for _ in pairs(s) do set_uris = set_uris + 1 end
   end

   local n = #lists
   local function pass_ace(out)
      local t0 = now_us()
      for i = 1, n do out[i] = ace(ctrl, lists[i]) end
      return now_us() - t0
   end
   local function pass_replica(out)
      rawset(ctrl, '_aoc_v1099_memo', {})
      local t0 = now_us()
      local ok, err = pcall(function()
         for i = 1, n do out[i] = replica(ctrl, lists[i]) end
      end)
      local dt = now_us() - t0
      rawset(ctrl, '_aoc_v1099_memo', nil)
      if not ok then error(err, 0) end
      return dt
   end

   local hits0 = V789.counters.cost_hits
   local a, b = {}, {}
   local best_a, best_b
   for _ = 1, rounds do
      local ta1 = pass_ace(a)
      local tb1 = pass_replica(b)
      local tb2 = pass_replica(b)
      local ta2 = pass_ace(a)
      local ta, tb = math.min(ta1, ta2), math.min(tb1, tb2)
      if not best_a or ta < best_a then best_a = ta end
      if not best_b or tb < best_b then best_b = tb end
   end
   local differ, stored_differ, first = 0, 0, ''
   for i = 1, n do
      if a[i] ~= b[i] then
         differ = differ + 1
         if first == '' then first = string.format('recipe %d: ace=%s replica=%s', i, tostring(a[i]), tostring(b[i])) end
      end
      if stored[i] ~= a[i] then stored_differ = stored_differ + 1 end
   end
   return {
      player = player_id,
      installed = installed,
      recipes = n,
      material_refs = material_refs,
      uri_refs = uri_refs,
      sets = set_count,
      set_uris = set_uris,
      differ = differ,
      stored_differ = stored_differ,
      first = first,
      rounds = rounds,
      ace_us = math.floor((best_a or 0) + 0.5),
      replica_us = math.floor((best_b or 0) + 0.5),
      hits = V789.counters.cost_hits - hits0,
      memo_left = rawget(ctrl, '_aoc_v1099_memo') ~= nil,
   }
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f583f38b
