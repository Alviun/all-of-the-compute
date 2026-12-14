--[[
   V-390 traveler attraction events (gate v390_fix, default OFF until
   the fixture matrix is judged). Stock's VisitAttraction action is the
   sole consumer of 'stonehearth:traveler:attraction_added' and
   '...:attraction_removed' (visit_attraction_action.lua:24-31,57-65),
   but no producer exists anywhere in stock or ACE: the real mutation
   runs TravelerAttractionComponent -> TravelerService:add/remove_
   attraction -> Town:add/remove_traveler_attraction, and Town updates
   membership without emitting either event
   (traveler_service.lua:55-68; town.lua:1758-1775).

   Effect: a traveler spawned before any attraction is deployed keeps
   VisitAttraction parked; a later deploy updates the itinerary without
   waking the waiting action, and removing the chosen target can leave
   stale think output until an unrelated AI restart.

   Contract form (VERIFIED V-390): wrap ONLY the two source-gated
   TravelerService methods, compare town membership before and after
   the original, and emit { entity = entity } exactly once on a real
   false->true (add) or true->false (remove). Duplicate adds and
   absent removes emit nothing. No Town wrappers, no second listener.
]]

local V390 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v390'))
local _installed = false
local _c = { add_calls = 0, add_emitted = 0, add_dup = 0,
             rm_calls = 0, rm_emitted = 0, rm_absent = 0,
             no_town = 0, err = 0 }
V390.counters = _c

-- Membership read through the first-party query; a read fault means
-- "unknown", and unknown never emits.
local function _has(entity)
   local ok, res = pcall(function()
      local town = stonehearth.town:get_town(entity:get_player_id())
      if town == nil then return nil end
      return town:has_traveler_attraction(entity) and true or false
   end)
   if not ok then return nil end
   return res
end

local function _install()
   local TS = stonehearth.traveler
   assert(TS ~= nil, 'traveler service missing')
   assert(rawget(TS, '_sperf_v390') == nil, 'already patched')

   local old_add = TS.add_attraction
   local old_rm = TS.remove_attraction
   assert(type(old_add) == 'function' and type(old_rm) == 'function',
      'add/remove_attraction missing')
   for name, span in pairs({ add_attraction = { 55, 60 },
                             remove_attraction = { 62, 67 } }) do
      local d = debug.getinfo(TS[name], 'S')
      assert(d.short_src:find('traveler_service', 1, true)
         and d.linedefined == span[1] and d.lastlinedefined == span[2],
         name .. ' drifted: ' .. tostring(d.linedefined) .. '-'
            .. tostring(d.lastlinedefined))
   end
   TS._sperf_v390 = true

   -- G-530: the DECISION is guarded, the synchronous trigger is NOT.
   -- radiant.events.trigger runs its listeners inline, so keeping it
   -- inside the pcall would swallow a native listener's error and
   -- turn a real fault into a silent counter bump. The trigger
   -- therefore sits outside, exactly where stock's own emitters put
   -- theirs, and propagates.
   local MPG = require 'lib.mp_gate'   -- SP-only: latched MP runs stock
   TS.add_attraction = function(self, entity)
      if MPG.latched() then return old_add(self, entity) end
      local before = _has(entity)
      _c.add_calls = _c.add_calls + 1
      local r = old_add(self, entity)
      local emit = false
      local okP = pcall(function()
         local after = _has(entity)
         if before == nil or after == nil then
            _c.no_town = _c.no_town + 1
            return
         end
         if before == false and after == true then
            _c.add_emitted = _c.add_emitted + 1
            emit = true
         elseif before == true then
            _c.add_dup = _c.add_dup + 1
         end
      end)
      if not okP then _c.err = _c.err + 1 end
      if emit then
         radiant.events.trigger(stonehearth.traveler,
            'stonehearth:traveler:attraction_added', { entity = entity })
         -- One bounded receipt per VM at the first real delivery, written
         -- AFTER the trigger returned (G-802): the event reached its
         -- listeners, it was not merely about to be sent.
         if _c.add_emitted == 1 then
            log:always('V390 DELIVERED #1 traveler add event emitted exactly once on the false->true edge (trigger returned)')
         end
      end
      return r
   end

   TS.remove_attraction = function(self, entity)
      if MPG.latched() then return old_rm(self, entity) end
      local before = _has(entity)
      _c.rm_calls = _c.rm_calls + 1
      local r = old_rm(self, entity)
      local emit = false
      local okP = pcall(function()
         local after = _has(entity)
         if before == nil or after == nil then
            _c.no_town = _c.no_town + 1
            return
         end
         if before == true and after == false then
            _c.rm_emitted = _c.rm_emitted + 1
            emit = true
         elseif before == false then
            _c.rm_absent = _c.rm_absent + 1
         end
      end)
      if not okP then _c.err = _c.err + 1 end
      if emit then
         radiant.events.trigger(stonehearth.traveler,
            'stonehearth:traveler:attraction_removed', { entity = entity })
      end
      return r
   end

   log:always('PATCH v390_fix INSTALLED (attraction add/remove now emit the events stock already consumes)')
end

-- V390CELL (gate v390_cell): drives the wrapped service against a
-- synthetic town so the emit ledger is provable without a traveler
-- bed. Legs: real add emits once; duplicate add emits nothing; real
-- remove emits once; absent remove emits nothing; a town-less entity
-- emits nothing and is counted.
local function _run_cell()
   local TS = stonehearth.traveler
   assert(rawget(TS, '_sperf_v390') == true, 'cell requires the fix installed')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end

   local members = {}
   local fake_town = {
      has_traveler_attraction = function(_, e) return members[e] == true end,
      add_traveler_attraction = function(_, e) members[e] = true end,
      remove_traveler_attraction = function(_, e) members[e] = nil end,
   }
   local town_for = { }
   local old_get_town = stonehearth.town.get_town
   stonehearth.town.get_town = function(_, pid)
      if pid == 'v390_cell' then return fake_town end
      if pid == 'v390_noplayer' then return nil end
      return old_get_town(stonehearth.town, pid)
   end

   local seen = { added = 0, removed = 0 }
   local l1 = radiant.events.listen(TS, 'stonehearth:traveler:attraction_added',
      function() seen.added = seen.added + 1 end)
   local l2 = radiant.events.listen(TS, 'stonehearth:traveler:attraction_removed',
      function() seen.removed = seen.removed + 1 end)

   local function mk(pid) return { get_id = function() return 1 end,
                                   get_player_id = function() return pid end } end
   local e = mk('v390_cell')
   local orphan = mk('v390_noplayer')

   local ok, err = pcall(function()
      local a0, r0 = _c.add_emitted, _c.rm_emitted
      TS:add_attraction(e)
      check(_c.add_emitted == a0 + 1, 'real add emits once')
      TS:add_attraction(e)
      check(_c.add_emitted == a0 + 1, 'duplicate add emits nothing')
      TS:remove_attraction(e)
      check(_c.rm_emitted == r0 + 1, 'real remove emits once')
      TS:remove_attraction(e)
      check(_c.rm_emitted == r0 + 1, 'absent remove emits nothing')
      local n0 = _c.no_town
      TS:add_attraction(orphan)
      check(_c.no_town == n0 + 1, 'town-less entity counted, not emitted')
   end)

   stonehearth.town.get_town = old_get_town
   pcall(function() l1:destroy() end)
   pcall(function() l2:destroy() end)
   if not ok then error(err) end

   -- The listeners above prove the events actually reach consumers.
   check(seen.added >= 1 and seen.removed >= 1, 'events reached a live listener')
   log:always('V390CELL %s legs=6 listener_added=%d listener_removed=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', seen.added, seen.removed,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V390.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v390_fix', true) ~= true then
      log:always('PATCH v390_fix SKIPPED (kill switch mods.aoc.v390_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v390_fix SKIPPED err=' .. tostring(err))
      return
   end
   local want_cell = radiant.util.get_config('v390_cell', false)
   if want_cell == true or want_cell == 'true' then
      -- Cells in this install phase run INLINE in the world-ready
      -- callback. Install happens before the world exists, and
      -- anything scheduled in that phase -- realtime timers and
      -- gameloop listeners alike -- is discarded at world creation.
      -- The cell needs live services, not simulation.
      local fired = false
      local function arm_cell()
         if fired then return end
         fired = true
         local okc, errc = pcall(_run_cell)
         if not okc then log:always('V390CELL FAIL err=%s', tostring(errc)) end
      end
      -- cells_boot village boots fire the benchmark's world-ready hook, not
      -- radiant:new_game on `radiant` (batch37). That hook runs at trigger
      -- depth 2 (world poll inside the gameloop trigger), and radiant parks
      -- listeners registered at depth > 1 in side tables until the outer
      -- trigger ends -- so this cell's own listeners never saw its synchronous
      -- triggers (batch34: listener_added=0). Step out to depth 1 first: run
      -- the cell on the next gameloop event instead of inside world-ready.
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
         radiant.events.listen_once(radiant, 'radiant:gameloop', arm_cell)
      end)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm_cell)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm_cell)
   end
end

return V390
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5f77f186
