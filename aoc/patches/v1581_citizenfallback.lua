--[[
   V-1581 A new citizen's fallback spot survives a save made during the search (gate v1581_fix, default on; kill switch
   mods.aoc.v1581_fix=false; server; MPGate.latched_for first).

   The game's AddCitizenEncounter (services/server/game_master/controllers/encounters/add_citizen_encounter.lua) keeps
   its searcher (choose_location_outside_town, which restarts after a load and calls back the bound method) in _sv but
   the fallback spot only in self._fallback_location (:18), which a save does not keep. After a load in the middle of
   the search the reachability check (:55) gets nil and an abort (:32) places the new citizen at nil. Seven content
   nodes use it (Amberstone discovery, the Orc War's old khan, ...). The same defect as V-1193 in ACE's lone wanderer.

   Fix: after the game's start (:14-24) the fallback spot is also written to _sv as three numbers; when the searcher
   calls back (:26-36) and self._fallback_location is missing (a loaded game), it is built again from them. A game saved
   before this fix has no numbers: the game's own _get_fallback_spawn_location (:62-68) chooses one again. Everything
   else is the game's. MP runs the game's.
]]

local MPGate = require 'lib.mp_gate'
local Point3 = _radiant.csg.Point3

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1581'))
local _installed = false
local _c = { saved = 0, restored = 0, rechosen = 0, faults = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.PATH = 'stonehearth.services.server.game_master.controllers.encounters.add_citizen_encounter'

local function _pin(fn, name, lo, hi)
   if type(fn) ~= 'function' then error(name .. ' missing', 0) end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('\\', '/')
   if not (src:find('encounters/add_citizen_encounter', 1, true) and d.linedefined == lo and d.lastlinedefined == hi) then
      error(name .. ' is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   return fn
end

-- the fallback spot again after a load: from the saved numbers, else the game's own choice once
function V.restore(self)
   if self._fallback_location ~= nil then return end
   local f = self._sv and self._sv._aoc_v1581_fallback
   if type(f) == 'table' and type(f.x) == 'number' and type(f.y) == 'number' and type(f.z) == 'number' then
      self._fallback_location = Point3(f.x, f.y, f.z)
      _c.restored = _c.restored + 1
   else
      self._fallback_location = self:_get_fallback_spawn_location()
      _c.rechosen = _c.rechosen + 1
   end
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1581 DELIVERED #1 a new citizen\'s search found its fallback spot again after a load')
   end
end

function V._wrap(C)
   if type(C) ~= 'table' then error('AddCitizenEncounter missing', 0) end
   if rawget(C, '_aoc_v1581') ~= nil then error('already patched', 0) end
   local start = _pin(C.start, 'start', 14, 24)
   local cb = _pin(C._find_location_callback, '_find_location_callback', 26, 36)
   _pin(C._get_fallback_spawn_location, '_get_fallback_spawn_location', 62, 68)
   C._aoc_v1581 = true
   C.start = function(self, ...)
      local res = { start(self, ...) }
      if not MPGate.latched_for('v1581_fix') then
         local ok, err = pcall(function()
            local p = self._fallback_location
            if p then
               self._sv._aoc_v1581_fallback = { x = p.x, y = p.y, z = p.z }
               self.__saved_variables:mark_changed()
               _c.saved = _c.saved + 1
            end
         end)
         if not ok then _c.faults = _c.faults + 1; log:always('V1581 fault saving the fallback spot: %s', tostring(err)) end
      end
      return unpack(res, 1, table.maxn(res))
   end
   C._find_location_callback = function(self, op, location, ...)
      if MPGate.latched_for('v1581_fix') then
         _c.delegated_mp = _c.delegated_mp + 1
      elseif self._fallback_location == nil then
         local ok, err = pcall(V.restore, self)
         if not ok then _c.faults = _c.faults + 1; log:always('V1581 fault restoring the fallback spot: %s', tostring(err)) end
      end
      return cb(self, op, location, ...)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1581_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1581_fix', true) == false then
      log:always('PATCH v1581_fix SKIPPED (kill switch mods.aoc.v1581_fix=false)')
      return
   end
   local ok, err = pcall(function() V._wrap(radiant.mods.require(V.PATH)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1581', _c) end) end
   log:always('PATCH v1581_fix %s', ok and 'INSTALLED (a new citizen\'s fallback spot is saved and found again after a load; MP runs the game\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a5c9f4d2
