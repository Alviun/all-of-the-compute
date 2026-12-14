--[[
   V-1384 / V-1385 / V-1386 cell (tools/cells/v1384.ps1; route aoc:drive_v1960 command 'v1384' with { op = ... }; the
   dispatcher refuses it without mods.aoc.drive_rpc, and this test module is not read in a player's game). Server.
     census   V-1384: the citizens' appeal components in the world, how many joined the one recipe listener, how many
              hold a listener of their own, the module's counters; V-1385: the hub's handlers and counters; V-1386:
              V-1126's record counters (pieces read in place)
     reveal   a citizen with a preference not yet discovered gets radiant:crafting:recipe_revealed for that item
              through the game's event: the flag before and after, and the listener's counters around it
     create   an oak log created and destroyed again: the hub's call count before (read a census afterwards)
]]

local CELL = {}

local function _req(name)
   local m = require(name)   -- not a tail call: env.lua resolves the mod from this frame
   return m
end

local function _appeals()
   local out = {}
   for id, e in pairs(_radiant.sim.get_all_entities()) do
      if id ~= 1 and e:is_valid() then
         local a = e:get_component('stonehearth:appeal')
         if type(a) == 'table' and type(rawget(a, '_sv') or a._sv) == 'table' then out[#out + 1] = a end
      end
   end
   return out
end

function CELL.census()
   local out = { ok_n = 1 }
   local V = _req('patches.v140_wins')
   local list = _appeals()
   local joined, own = 0, 0
   local rv = V._rv
   for _, a in ipairs(list) do
      if rv and rv.at[a] ~= nil then joined = joined + 1 end
      if rawget(a, '_sperf_recipe_listener') ~= nil then own = own + 1 end
   end
   local c = V.counters_v1384 or {}
   out.appeals, out.joined, out.own = #list, joined, own
   out.members, out.reveals, out.hits, out.errors, out.left = c.members, c.reveals, c.hits, c.errors, c.left
   out.listener = (rv and rv.listener ~= nil) and 1 or 0
   local H = _req('lib.post_create')
   out.hub_handlers, out.hub_calls, out.hub_errors, out.hub_own = H.counters.handlers, H.counters.calls, H.counters.errors, H.counters.own
   out.hub_names = table.concat(H.names(), ',')
   local S = _req('patches.v1126_subsetrecord')
   local sc = S.counters
   out.rec_state = tostring((S.state()))
   out.rec_pieces, out.rec_stored, out.rec_from_record, out.rec_computed, out.rec_bad = sc.pieces, sc.stored, sc.from_record, sc.computed, sc.record_bad
   return out
end

function CELL.reveal()
   local V = _req('patches.v140_wins')
   for _, a in ipairs(_appeals()) do
      local prefs, flags = a._sv.item_preferences, a._sv.item_discovered_flags
      if type(prefs) == 'table' and type(flags) == 'table' then
         for uri in pairs(prefs) do
            if not flags[uri] then
               local c = V.counters_v1384 or {}
               local hits0, reveals0 = c.hits or 0, c.reveals or 0
               radiant.events.trigger(radiant, 'radiant:crafting:recipe_revealed', { recipe_data = { product_uri = uri } })
               return { ok_n = 1, uri = uri, before = 0, after = flags[uri] and 1 or 0, hits = (c.hits or 0) - hits0,
                        reveals = (c.reveals or 0) - reveals0, own = rawget(a, '_sperf_recipe_listener') ~= nil and 1 or 0 }
            end
         end
      end
   end
   return { ok_n = 0, err = 'no citizen with an undiscovered preference' }
end

function CELL.create()
   local H = _req('lib.post_create')
   local calls0 = H.counters.calls
   local e = radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = '' })
   local id = e and e:get_id() or -1
   radiant.entities.destroy_entity(e)
   return { ok_n = 1, calls_before = calls0, calls_now = H.counters.calls, id = id }
end

function CELL.drive(arg)
   local op = tostring(arg and arg.op or '')
   local f = CELL[op]
   assert(type(f) == 'function' and op ~= 'drive' and op:sub(1, 1) ~= '_', 'v1384_cell: unknown op ' .. op)
   local ok, r = pcall(f, arg)
   if not ok then return { ok_n = 0, err = tostring(r) } end
   return r
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0f5ae9e8
