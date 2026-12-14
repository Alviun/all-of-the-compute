--[[
   V-1193 A lone wanderer's fallback spot survives a save made during the search (gate v1193_fix, default on; kill switch
   mods.aoc.v1193_fix=false; server, with ACE, MPGate first).

   ACE's AddLoneWanderer (data/gm/campaigns/game_events/arcs/trigger/game_events/encounters/add_lone_wanderer.lua) keeps
   its searcher and callback in _sv but the fallback spot only in self._fallback_location (:72), which a save does not
   keep. A load in the middle of the search hands nil to the reachability check (:64) and, on abort, to the placement
   (:41): the new citizen is created and placed at nil.

   Fix: after ACE's _find_spawn_location (:71-78) the fallback spot is also written to _sv as three numbers; when the
   searcher calls back (:35-45) and self._fallback_location is missing (a loaded game), it is built again from them. A
   game saved before this fix has no numbers: ACE's own _get_fallback_spawn_location (:23-33) chooses one again (a new
   random start, the old choice is gone). Everything else is ACE's. MP runs ACE's.
]]

local MPGate = require 'lib.mp_gate'
local Point3 = _radiant.csg.Point3

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1193'))
local _installed = false
local _c = { saved = 0, restored = 0, rechosen = 0, faults = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.PATH = 'stonehearth_ace/data/gm/campaigns/game_events/arcs/trigger/game_events/encounters/add_lone_wanderer'

local function _pin(fn, name, lo, hi)
   if type(fn) ~= 'function' then error(name .. ' missing', 0) end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('\\', '/')
   if not (src:find('encounters/add_lone_wanderer', 1, true) and d.linedefined == lo and d.lastlinedefined == hi) then
      error(name .. ' is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   return fn
end

-- the fallback spot again after a load: from the saved numbers, else ACE's own choice once
function V.restore(self)
   if self._fallback_location ~= nil then return end
   local f = self._sv and self._sv._aoc_v1193_fallback
   if type(f) == 'table' and type(f.x) == 'number' and type(f.y) == 'number' and type(f.z) == 'number' then
      self._fallback_location = Point3(f.x, f.y, f.z)
      _c.restored = _c.restored + 1
   else
      self._fallback_location = self:_get_fallback_spawn_location()
      _c.rechosen = _c.rechosen + 1
   end
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1193 DELIVERED #1 a lone wanderer\'s search found its fallback spot again after a load')
   end
end

function V._wrap(C)
   if type(C) ~= 'table' then error('AddLoneWanderer missing', 0) end
   if rawget(C, '_aoc_v1193') ~= nil then error('already patched', 0) end
   local find = _pin(C._find_spawn_location, '_find_spawn_location', 71, 78)
   local cb = _pin(C._find_location_callback, '_find_location_callback', 35, 45)
   _pin(C._get_fallback_spawn_location, '_get_fallback_spawn_location', 23, 33)
   C._aoc_v1193 = true
   C._find_spawn_location = function(self, ...)
      local res = { find(self, ...) }
      if not MPGate.latched() then
         local ok, err = pcall(function()
            local p = self._fallback_location
            if p then
               self._sv._aoc_v1193_fallback = { x = p.x, y = p.y, z = p.z }
               self.__saved_variables:mark_changed()
               _c.saved = _c.saved + 1
            end
         end)
         if not ok then _c.faults = _c.faults + 1; log:always('V1193 fault saving the fallback spot: %s', tostring(err)) end
      end
      return unpack(res, 1, table.maxn(res))
   end
   C._find_location_callback = function(self, op, location, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
      elseif self._fallback_location == nil then
         local ok, err = pcall(V.restore, self)
         if not ok then _c.faults = _c.faults + 1; log:always('V1193 fault restoring the fallback spot: %s', tostring(err)) end
      end
      return cb(self, op, location, ...)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1193_fix', true) == false then
      log:always('PATCH v1193_fix SKIPPED (kill switch mods.aoc.v1193_fix=false)')
      return
   end
   local ok, err = pcall(function() V._wrap(radiant.mods.load_script('/' .. V.PATH .. '.lua')) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1193', _c) end) end
   log:always('PATCH v1193_fix %s', ok and 'INSTALLED (a lone wanderer\'s fallback spot is saved and found again after a load; MP runs ACE\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6fa63099
