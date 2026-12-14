--[[
   V-1191 (kill switch mods.aoc.v1191_fix, default on; server; ACE only: the rescue's cleanup is ACE's script).

   After a town is wiped, ACE's rescue runs ClearHostiles:start (data/gm/campaigns/game_events/arcs/trigger/
   game_events/encounters/clear_hostiles.lua:3-18): every citizen of the listed NPC kingdoms gets
   stonehearth:depart_visible_area, which ends in destroy_entity and never sends stonehearth:kill_event
   (depart_visible_area_action.lua:45-48, entities.lua:127-137). A campaign step that waits for that event from one of
   them (the Orc War's red camp boss: wait_for_red_camp_boss_killed.json) then never moves on.

   Rule (Alviun 2026-11-16, CR-428): the cleanup spares every creature a running campaign step waits to see killed;
   everything else leaves as before. A spared creature stays where it is; nothing is turned into a kill and no reward
   is given. It holds for every player's campaigns. The waits are read at the moment of the rescue from the game
   masters' saved trees: a controller whose _sv.event is stonehearth:kill_event and whose listener is live (_listener,
   or _listeners when _sv.is_multi; each listed source). Nothing of AOC's own is saved and nothing listens. A tree the
   read does not finish (MAX_TABLES) spares what was found; a failed read spares nothing (the stock cleanup).

   The body is a replica of the pinned ACE body with one added condition. MP: the stock body (MPGate).
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1191'))
local CLASS = 'stonehearth_ace.data.gm.campaigns.game_events.arcs.trigger.game_events.encounters.clear_hostiles'
V.PIN = { 'stonehearth_ace/data/gm/campaigns/game_events/arcs/trigger/game_events/encounters/clear_hostiles.lua', 3, 18, 'd6042d6a:1140' }
V.KILL_EVENT = 'stonehearth:kill_event'
V.MAX_TABLES = 200000
local _c = { rescues = 0, spared = 0, sent = 0, waits = 0, read_faults = 0, capped = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
local _installed, _wrapped = false, false

-- a live kill wait: the waiter's saved event and source, and the listener the stock waiter holds while it waits
-- (wait_for_event_encounter.lua:76-104; stop() and _on_event_triggered's path drop them)
local function _add_wait(t, sv, out)
   if sv.event ~= V.KILL_EVENT then return end
   if sv.is_multi then
      local ls = rawget(t, '_listeners')
      if type(ls) ~= 'table' or next(ls) == nil or type(sv.source) ~= 'table' then return end
      for _, e in pairs(sv.source) do
         if type(e) == 'userdata' and e:is_valid() then out[e:get_id()] = true end
      end
      _c.waits = _c.waits + 1
   else
      local e = sv.source
      if rawget(t, '_listener') == nil or type(e) ~= 'userdata' or not e:is_valid() then return end
      out[e:get_id()] = true
      _c.waits = _c.waits + 1
   end
end

-- entity id -> true for every creature a live kill wait in any game master's saved tree names; nil when the read
-- failed. Only saved state is walked (a controller's _sv and the plain tables inside it), never userdata.
function V.protected()
   local out, seen, n = {}, {}, 0
   local ok = pcall(function()
      local stack = {}
      for _, gm in pairs(stonehearth.game_master:get_all_game_masters()) do stack[#stack + 1] = gm end
      while #stack > 0 do
         local t = table.remove(stack)
         if not seen[t] then
            seen[t] = true
            n = n + 1
            if n > V.MAX_TABLES then
               _c.capped = _c.capped + 1
               return
            end
            local sv = rawget(t, '_sv')
            if type(sv) == 'table' then
               _add_wait(t, sv, out)
               if not seen[sv] then stack[#stack + 1] = sv end
            else
               for _, v in pairs(t) do
                  if type(v) == 'table' and not seen[v] then stack[#stack + 1] = v end
               end
            end
         end
      end
   end)
   if not ok then
      _c.read_faults = _c.read_faults + 1
      return nil
   end
   return out
end

local function _receipt(n)
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1191 DELIVERED #1 the rescue spared %d creature(s) a campaign waits to see killed', n) end)
end

-- replica of ACE clear_hostiles.lua:3-18 with one condition: a protected citizen is not sent away
function V._wrap(orig)
   return function(self, ctx, data)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ctx, data)
      end
      _c.rescues = _c.rescues + 1
      local spare = V.protected()
      local spared = 0
      for kingdom, check in pairs(data.kingdoms) do
         local population = stonehearth.population:get_population(kingdom)

         if population then
            for _, citizen in population:get_citizens():each() do
               if radiant.entities.exists(citizen) then
                  if spare and spare[citizen:get_id()] then
                     spared = spared + 1
                  else
                     citizen:get_component('stonehearth:ai')
                            :get_task_group('stonehearth:task_groups:solo:unit_control')
                            :create_task('stonehearth:depart_visible_area', { give_up_after = '3h' })
                            :start()
                     _c.sent = _c.sent + 1
                  end
               end
            end
         end
      end
      _c.spared = _c.spared + spared
      if spared > 0 then _receipt(spared) end
   end
end

function V._install(C)
   assert(type(C) == 'table', 'ClearHostiles class missing')
   assert(rawget(C, '_aoc_v1191') == nil, 'already patched')
   local fn = rawget(C, 'start')
   local ok, why = TIG._matches(fn, V.PIN)
   assert(ok, 'start is not the pinned ACE body: ' .. tostring(why))
   C._aoc_v1191 = true
   C.start = V._wrap(fn)
end

function V.state()
   local out = { installed = _wrapped and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1191_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1191_fix', true) == false then
      log:always('PATCH v1191_fix SKIPPED (kill switch mods.aoc.v1191_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   _wrapped = ok
   if not ok then
      log:always('PATCH v1191_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1191', _c) end)
   log:always('PATCH v1191_fix INSTALLED (the rescue cleanup spares a creature a campaign waits to see killed; MP runs ACE\'s body)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e425928b
