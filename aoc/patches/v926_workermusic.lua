--[[
   V-926 (gate v926_fix; kill switch mods.aoc.v926_fix=false; SP only via lib.mp_gate; Alviun 2026-11-01: workers that
   hide in the forest until they despawn should not keep the combat music on). The town's threat level is the sum of
   the menace of every hostile a citizen sees (population_faction.lua:789-818, 963-983); once a real fight set in_combat
   it stays on until that sum drops to 0.05, and the client plays combat music while it is above 0.109 (ACE
   ace_sound_service.lua:85-103). Goblin NPC workers have menace 20 (monster_tuning goblins/worker, worker_thief) and a
   job whose AI only flees and cowers (jobs/npc_jobs/npc_worker: ai packs wimpy/panic/flee/cower), so four of them
   hiding within 64 blocks of a citizen hold the music at threat 80 with nobody to fight.
   Stock also counts every seen hostile without a menace attribute as 0.1 (:784), so a few tents, totems or other
   buildings of a camp keep the sum above 0.109 after a fight (Alviun 2026-11-01: "ja men utöka det").
   Fix: a pinned replica of _update_threat_level (:963-983) that leaves out a seen hostile whose job description has
   is_npc_job and the role worker_job, unless it is in combat right now, and a seen hostile with no stonehearth:ai
   component (it cannot act, let alone fight; turrets and siege units carry AI). The threat datastore is read only by the client
   music (get_threat_data_command, sound_service.lua:172-183); the global vision, the new_threat event the missions'
   sighted bulletins listen to and every combat decision are unchanged.
]]

local MPGate = require 'lib.mp_gate'

local V926 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v926'))
local _installed = false
local _c = { updates = 0, skipped = 0, skipped_noai = 0, mp = 0, faults = 0, delivered = 0, destroyed = 0, destroyed_delivered = 0 }
V926.counters = _c
V926._cell_active = false   -- set by patches/v1960_cell.lua for its call: the receipt stays unspent

local FILE = 'services/server/population/population_faction'
V926.PIN = { 963, 983, '55b02ed4:708' }

V926._deps = {
   job_json = function(uri) return radiant.resources.load_json(uri, true, false) end,
}

local _job_cache = {}

-- Lua 5.1 dump without the top-level source string (the v643 form): code, constants, line info and names.
function V926.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for i = 1, #body do h = (h * 33 + body:byte(i)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _worker_job(uri)
   local hit = _job_cache[uri]
   if hit == nil then
      hit = false
      local data = V926._deps.job_json(uri)
      if type(data) == 'table' and data.is_npc_job == true and type(data.roles) == 'table' then
         for _, role in ipairs(data.roles) do
            if role == 'worker_job' then hit = true end
         end
      end
      _job_cache[uri] = hit
   end
   return hit
end

-- a hostile that cannot fight (no AI: a camp building) or only flees (an NPC worker job, not fighting right now);
-- the second result names the rule for the counters
function V926.is_noncombatant(entity)
   if not (entity and entity:is_valid()) then return false end
   if entity:get_component('stonehearth:ai') == nil then return true, 'noai' end
   local job = entity:get_component('stonehearth:job')
   local uri = job and job:get_job_uri()
   if type(uri) ~= 'string' or not _worker_job(uri) then return false end
   local cs = entity:get_component('stonehearth:combat_state')
   return not (cs and cs:is_in_combat())
end

-- population_faction.lua:963-983 with the noncombatant entries left out of the sum
local function _update_threat_level(self)
   local threat_level = 0
   for _, entry in pairs(self._global_vision) do
      local ok, skip, why = pcall(V926.is_noncombatant, entry.entity)
      if not ok then _c.faults = _c.faults + 1 end
      if ok and skip then
         _c.skipped = _c.skipped + 1
         if why == 'noai' then _c.skipped_noai = _c.skipped_noai + 1 end
      else
         threat_level = threat_level + entry.threat_level
      end
   end

   local threat_d = self._sv.threat_data:get_data()
   local in_combat = threat_d.in_combat or false

   -- if total threat level is 0 then we are not longer in combat
   if threat_level <= 0.05 then
      self:_create_combat_listener()
      in_combat = false
   end

   -- update the threat level
   self._sv.threat_data:set_data({
      threat_level = threat_level,
      in_combat = in_combat
   })
   return threat_level
end

function V926._wrap(PF)
   local old = rawget(PF, '_update_threat_level')
   assert(type(old) == 'function', '_update_threat_level missing')
   assert(rawget(PF, '_aoc_v926') == nil, 'already patched')
   local d = debug.getinfo(old, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find(FILE, 1, true) and d.linedefined == V926.PIN[1] and d.lastlinedefined == V926.PIN[2],
      '_update_threat_level is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local h = V926.body_hash(old)
   assert(h == V926.PIN[3], '_update_threat_level body differs: read ' .. tostring(h) .. ' pinned ' .. V926.PIN[3])
   rawset(PF, '_aoc_v926', true)
   V926._wrapped = true
   rawset(PF, '_update_threat_level', function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ...)
      end
      -- V-1277 (patches/v1276_gone.lua sets V926.skip_destroyed): destroy() takes the threat data away but leaves the
      -- amenity listener, so a destroyed population still gets here; it has no threat level to update
      if V926.skip_destroyed and self._sv.threat_data == nil then
         _c.destroyed = _c.destroyed + 1
         if _c.destroyed_delivered == 0 and not V926._cell_active then
            _c.destroyed_delivered = 1
            pcall(function() log:always('V1277 DELIVERED #1 a destroyed population\'s threat level was not updated') end)
         end
         return
      end
      _c.updates = _c.updates + 1
      local before = _c.skipped
      _update_threat_level(self)
      if _c.skipped > before and _c.delivered == 0 and not V926._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V926 DELIVERED #1 a fleeing NPC worker or a hostile without AI no longer kept the threat level (combat music) up') end)
      end
   end)
end

function V926.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v926_fix', true) == false then
      log:always('PATCH v926_fix SKIPPED (kill switch mods.aoc.v926_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V926._wrap(radiant.mods.require('stonehearth.services.server.population.population_faction'))
   end)
   if not ok then
      log:always('PATCH v926_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v926', _c) end)
   log:always('PATCH v926_fix INSTALLED (hostile NPC workers that are not fighting and hostiles without AI leave the threat level that keeps the combat music; MP keeps stock)')
end

return V926
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 044cf5ca
