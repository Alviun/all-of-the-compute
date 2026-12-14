--[[
   V-1582 A collection quest watches its giver again after a load (gate v1582_fix, default on; kill switch
   mods.aoc.v1582_fix=false; server; MPGate.latched_for first).

   The game's CollectionQuest (services/server/game_master/controllers/encounters/collection_quest_encounter.lua) ends
   its arc when the quest's source entity goes (the goblin shakedown boss, a blue-tier loot chest): start (:79-84) binds
   _start_source_listener (:479-489) to the source's radiant:entity:pre_destroy. The listener is not saved and neither
   restore (:25-30), post_activate (:32-45) nor ACE's restore (ace_collection_quest_encounter.lua:9-14) binds it again,
   so after a load a destroyed source leaves the bulletin, the deadline timer and the inventory trace for good.

   Fix: after the game's post_activate, when the quest still runs (it has a bulletin or a deadline timer; stop() clears
   both) and its saved source is a valid entity and no listener is bound, the game's own _start_source_listener binds
   it once. A quest without a source, a stopped one or one whose source is already gone is the game's. MP runs the
   game's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1582'))
local _installed = false
local _c = { activations = 0, rebound = 0, faults = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.PATH = 'stonehearth.services.server.game_master.controllers.encounters.collection_quest_encounter'

local function _pin(fn, name, lo, hi)
   if type(fn) ~= 'function' then error(name .. ' missing', 0) end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('\\', '/')
   if not (src:find('encounters/collection_quest_encounter', 1, true) and d.linedefined == lo and d.lastlinedefined == hi) then
      error(name .. ' is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   return fn
end

-- the source listener again after a load, once, for a running quest with a valid source
function V.rebind(self)
   if self._source_listener then return false end
   local sv = self._sv
   local source = sv and sv.source_entity
   if not (sv.ctx and (sv.bulletin or sv.collection_timer)) then return false end
   if not (source and source.is_valid and source:is_valid()) then return false end
   self:_start_source_listener()
   _c.rebound = _c.rebound + 1
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1582 DELIVERED #1 a loaded collection quest watches its giver again')
   end
   return true
end

function V._wrap(C)
   if type(C) ~= 'table' then error('CollectionQuest missing', 0) end
   if rawget(C, '_aoc_v1582') ~= nil then error('already patched', 0) end
   local post = _pin(C.post_activate, 'post_activate', 32, 45)
   _pin(C._start_source_listener, '_start_source_listener', 479, 489)
   C._aoc_v1582 = true
   C.post_activate = function(self, ...)
      local res = { post(self, ...) }
      if MPGate.latched_for('v1582_fix') then
         _c.delegated_mp = _c.delegated_mp + 1
      else
         _c.activations = _c.activations + 1
         local ok, err = pcall(V.rebind, self)
         if not ok then _c.faults = _c.faults + 1; log:always('V1582 fault binding the source listener: %s', tostring(err)) end
      end
      return unpack(res, 1, table.maxn(res))
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1582_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1582_fix', true) == false then
      log:always('PATCH v1582_fix SKIPPED (kill switch mods.aoc.v1582_fix=false)')
      return
   end
   local ok, err = pcall(function() V._wrap(radiant.mods.require(V.PATH)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1582', _c) end) end
   log:always('PATCH v1582_fix %s', ok and 'INSTALLED (a loaded collection quest watches its giver again; MP runs the game\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 30de1a65
