--[[
   Memory the game keeps but never reads again (batch 2, memory group; server; one kill switch each, default on;
   MPGate.latched_for first; a PATCH INSTALLED/SKIPPED row per switch; one bounded DELIVERED receipt each, never while
   V._cell_active). Narrow wrappers on pinned bodies (source, span and string.dump hash); no body replica.

   V-748 (the tagged placement filter cached with the first action that made it) is retired: ACE 0.9.6.22 passes the
     tag as a local and keys the filter by it (place_item_type_tag_on_structure.lua:150-154), so no action is held.
   V-752 (v752_fix) PopulationFaction:_get_threat_level (population_faction.lua 774-787) memoizes every visitor's
     hostility by id in _entity_hostility, cleared only when the amenity changes, so the ids of dead or long gone
     visitors stay. After the body adds an entry, once the entries added since the last sweep reach
     max(V.SWEEP_MIN, the entries the last sweep kept), the entries whose entity no longer exists are dropped. The memo
     is read only for a visitor that has just passed is_valid (_on_seen_by :790-794) and entity ids are not reused,
     so a dropped entry is never read again. Live visitors keep their entries (also a stale one, as stock).
   V-757 (v757_fix) ACE's create_camp_command (ace_game_creation_service.lua 60-339) places the reembarked pets and
     ends at ACE's empty "clear out references to their reembarked pets" (:334-335): _reembark_pets[player] keeps the
     pet entities for the session. After a call that returns with the player's camp placed, that player's list is
     dropped. No pet is destroyed; a call that raises leaves the list as ACE does. The list's only reader is
     generate_citizens_for_reembark_command (:342-395, before a camp; pinned with its writer :397-541). Outermost on
     the slot: ACE's body or V-1145's guard over it.
]]
local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v733mem'))

local V = {}
local _installed = false
local _c = { hostility_added = 0, hostility_sweeps = 0, hostility_released = 0,
             camps = 0, pet_lists_released = 0, pet_refs_released = 0,
             delivered_v752 = 0, delivered_v757 = 0 }
V.counters = _c
V._cell_active = false
V.on = {}
V.orig = {}
V.SWEEP_MIN = 64

V.PINS = {
   v752 = { 'stonehearth/services/server/population/population_faction.lua', 774, 787, '481155e3:717' },
   v757_camp = { 'stonehearth_ace/monkey_patches/ace_game_creation_service.lua', 60, 339, '0d24db19:9890' },
   v757_gen = { 'stonehearth_ace/monkey_patches/ace_game_creation_service.lua', 342, 395, '7525f50f:2190' },
   v757_apply = { 'stonehearth_ace/monkey_patches/ace_game_creation_service.lua', 397, 541, '1d390839:6277' },
}

local function _receipt(key, msg)
   if V._cell_active or _c['delivered_' .. key] ~= 0 then return end
   _c['delivered_' .. key] = 1
   pcall(function() log:always('%s DELIVERED #1 %s', key:upper(), msg) end)
end

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _hash(fn)
   local TIG = require('patches.thought_icon_guard')
   local h = TIG.body_hash(fn)
   return h
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   local h = _hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

local function _from(fn, file)
   return type(fn) == 'function' and _src(fn):find(file, 1, true) ~= nil
end

------------------------------------------------------------------------------------------------------------ V-752
local _memo752 = setmetatable({}, { __mode = 'k' })   -- a faction's memo table -> { added since the last sweep, limit }

local function _alive(id)
   local e = radiant.entities.get_entity(id)
   return e ~= nil and e:is_valid()
end

-- drops the entries whose entity no longer exists; returns released, kept
function V.sweep752(memo)
   local released, kept = 0, 0
   for id in pairs(memo) do
      local ok, alive = pcall(_alive, id)
      if ok and alive == false then
         memo[id] = nil
         released = released + 1
      else
         kept = kept + 1
      end
   end
   _c.hostility_sweeps = _c.hostility_sweeps + 1
   if released > 0 then
      _c.hostility_released = _c.hostility_released + released
      _receipt('v752', 'a population\'s hostility memo dropped the ids of visitors that no longer exist')
   end
   return released, kept
end

function V.state752(memo)
   return _memo752[memo]
end

local function _added752(memo, id, ...)
   if memo[id] ~= nil then
      _c.hostility_added = _c.hostility_added + 1
      local st = _memo752[memo]
      if st == nil then
         local n = 0
         for _ in pairs(memo) do n = n + 1 end
         st = { n = 0, limit = math.max(V.SWEEP_MIN, n) }
         _memo752[memo] = st
      end
      st.n = st.n + 1
      if st.n >= st.limit then
         local _, kept = V.sweep752(memo)
         st.n, st.limit = 0, math.max(V.SWEEP_MIN, kept)
      end
   end
   return ...
end

local function _wrap752(orig)
   return function(self, visitor, visitor_id, ...)
      if MPGate.latched_for('v752_fix') then return orig(self, visitor, visitor_id, ...) end
      local memo = self._entity_hostility
      if type(memo) ~= 'table' or visitor_id == nil or memo[visitor_id] ~= nil then
         return orig(self, visitor, visitor_id, ...)
      end
      return _added752(memo, visitor_id, orig(self, visitor, visitor_id, ...))
   end
end

local function _install752()
   local PF = radiant.mods.require('stonehearth.services.server.population.population_faction')
   assert(type(PF) == 'table' and rawget(PF, '_aoc_v752') == nil, 'PopulationFaction class missing or already patched')
   local f = rawget(PF, '_get_threat_level')
   local ok, why = _pinned(f, V.PINS.v752)
   assert(ok, '_get_threat_level is not the game\'s 774-787 (read ' .. tostring(why) .. ')')
   rawset(PF, '_aoc_v752', true)
   V.orig.v752 = f
   PF._get_threat_level = _wrap752(f)
end

------------------------------------------------------------------------------------------------------------ V-757
local function _camp_placed(player_id)
   local placed = stonehearth.population:get_population(player_id):is_camp_placed()
   return placed
end

local function _release757(self, session, ...)
   -- the engine's session is userdata, not a table (V-1534's two-player cell, cells_fix_20261207_082712): its player_id
   -- is read whatever its type (the first form read only a table's, so in a real game no list was ever released)
   local ok, player_id = pcall(function() return session.player_id end)
   if not ok then player_id = nil end
   local pets = rawget(self, '_reembark_pets')
   local list = player_id ~= nil and type(pets) == 'table' and pets[player_id] or nil
   if list ~= nil then
      local ok, placed = pcall(_camp_placed, player_id)
      if ok and placed == true then
         pets[player_id] = nil
         _c.pet_lists_released = _c.pet_lists_released + 1
         _c.pet_refs_released = _c.pet_refs_released + (type(list) == 'table' and #list or 0)
         _receipt('v757', 'a placed camp dropped the reembarked pets\' staging list')
      end
   end
   return ...
end

local function _wrap757(orig)
   return function(self, session, ...)
      if MPGate.latched_for('v757_fix') then return orig(self, session, ...) end
      _c.camps = _c.camps + 1
      return _release757(self, session, orig(self, session, ...))
   end
end

local function _install757()
   local C = radiant.mods.require('stonehearth.services.server.game_creation.game_creation_service')
   assert(type(C) == 'table' and rawget(C, '_aoc_v757') == nil, 'GameCreationService class missing or already patched')
   -- the list's writer and its only other reader are ACE's (V-484's diagnostics may wrap the reader)
   local gen = rawget(C, 'generate_citizens_for_reembark_command')
   local okg, whyg = _pinned(gen, V.PINS.v757_gen)
   assert(okg or (rawget(C, '_sperf_v484') == true and _from(gen, 'v484_roster_diag.lua')),
      'generate_citizens_for_reembark_command is not ACE\'s 342-395 (read ' .. tostring(whyg) .. ')')
   local oka, whya = _pinned(rawget(C, '_apply_reembark_settings_to_citizen'), V.PINS.v757_apply)
   assert(oka, '_apply_reembark_settings_to_citizen is not ACE\'s 397-541 (read ' .. tostring(whya) .. ')')
   local f = rawget(C, 'create_camp_command')
   local ok, why = _pinned(f, V.PINS.v757_camp)
   assert(ok or (rawget(C, '_aoc_v1145') == true and _from(f, 'v1145_dashguards2.lua')),
      'create_camp_command is neither ACE\'s 60-339 nor V-1145\'s guard (read ' .. tostring(why) .. ')')
   rawset(C, '_aoc_v757', true)
   V.orig.v757 = f
   C.create_camp_command = _wrap757(f)
end

------------------------------------------------------------------------------------------------------------ install
local TEXT = {
   v752_fix = 'a population\'s hostility memo drops the ids of visitors that no longer exist; same threat levels',
   v757_fix = 'the reembarked pets\' staging list is dropped once the camp is placed; no pet is destroyed',
}
local KEYS = { 'v752_fix', 'v757_fix' }
local ACE_ONLY = { v757_fix = true }
local BODY = { v752_fix = _install752, v757_fix = _install757 }

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, k in ipairs(KEYS) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', k) end
      return
   end
   local ace = rawget(_G, 'stonehearth_ace') ~= nil
   for _, k in ipairs(KEYS) do
      if radiant.util.get_config(k, true) == false then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', k, k)
      elseif ACE_ONLY[k] and not ace then
         log:always('PATCH %s SKIPPED (ACE not present)', k)
      else
         local ok, err = pcall(BODY[k])
         if ok then
            V.on[k] = true
            log:always('PATCH %s INSTALLED (%s)', k, TEXT[k])
         else
            log:always('PATCH %s SKIPPED err=%s', k, tostring(err))
         end
      end
   end
   pcall(function() require('lib.perf_counters').register('v733mem', _c) end)
end

function V.state()
   local o = {}
   for k, v in pairs(_c) do o[k] = v end
   for _, k in ipairs(KEYS) do o['on_' .. k] = V.on[k] and 1 or 0 end
   return o
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ddba1f46
