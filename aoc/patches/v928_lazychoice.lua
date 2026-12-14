--[[
   V-928 (gate v928_fix, default on after its cells; kill switch mods.aoc.v928_fix=false; on in multiplayer too (Alviun G-1256; v928_mp=false -> stock in MP); Codex
   G-1253, Alviun 2026-11-01: in 0.96). Stock CombatService:_choose_combat_action (combat_service.lua:649-676; ACE's
   choose_attack_action/choose_defense_action call it, ace_combat_service.lua:494-545, as do healing and summon attacks)
   builds a candidate table for every choice, also when no option or a single one passes the filter.
   Fix: a pinned replica (span + body hash) that keeps the first accepted option in a local and builds the table only
   when a second one at the same priority is accepted. Every filter call and its order up to the first lower-priority
   acceptance are the shipped ones (the cooldown getters may clean expired state), and a single option still draws
   rng:get_int(1, 1), so the shared RNG stream is unchanged. No pool, cache, retry or timing change.
]]

local MPGate = require 'lib.mp_gate'

local V928 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v928'))
local _installed = false
local _c = { choices = 0, single = 0, none = 0, multi = 0, mp = 0 }
V928.counters = _c
V928.PIN = { 649, 676, '7edc8161:953' }
local FILE = 'services/server/combat/combat_service'

V928._deps = {
   rng = function() return _radiant.math.get_default_rng() end,
}

-- Lua 5.1 dump without the top-level source string (the v643 form)
function V928.body_hash(fn)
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

-- combat_service.lua:649-676 with the candidate table made lazily
local function _choose_combat_action(self, entity, actions, filter_fn)
   local combat_state = self:get_combat_state(entity)
   local first, candidates = nil, nil
   local priority = nil

   for _, action_info in ipairs(actions) do
      if filter_fn(combat_state, action_info) then
         if not priority or action_info.priority == priority then
            -- add the available action and any other actions at the same priority
            if first == nil then
               first = action_info
            else
               if candidates == nil then candidates = { first } end
               table.insert(candidates, action_info)
            end
            priority = action_info.priority
         else
            -- lower priority action, nothing else to find (recall that actions is sorted by priority)
            assert(action_info.priority < priority)
            break
         end
      end
   end

   _c.choices = _c.choices + 1
   if first == nil then
      _c.none = _c.none + 1
      return nil
   end
   local rng = V928._deps.rng()
   if candidates == nil then
      _c.single = _c.single + 1
      rng:get_int(1, 1)   -- the shipped draw for one candidate, kept for the shared RNG stream
      return first
   end
   _c.multi = _c.multi + 1
   local roll = rng:get_int(1, #candidates)
   return candidates[roll]
end
V928._choose_combat_action = _choose_combat_action

function V928._wrap(CS)
   assert(type(CS) == 'table', 'CombatService missing')
   assert(rawget(CS, '_aoc_v928') == nil, 'already patched')
   local old = CS._choose_combat_action
   assert(type(old) == 'function', '_choose_combat_action missing')
   local d = debug.getinfo(old, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find(FILE, 1, true) and d.linedefined == V928.PIN[1] and d.lastlinedefined == V928.PIN[2],
      '_choose_combat_action is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local h = V928.body_hash(old)
   assert(h == V928.PIN[3], '_choose_combat_action body differs: read ' .. tostring(h) .. ' pinned ' .. V928.PIN[3])
   rawset(CS, '_aoc_v928', true)
   rawset(CS, '_choose_combat_action', function(self, ...)
      if MPGate.latched_for('v928_fix') then
         _c.mp = _c.mp + 1
         return old(self, ...)
      end
      return _choose_combat_action(self, ...)
   end)
end

function V928.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v928_fix', true) == false then
      log:always('PATCH v928_fix SKIPPED (kill switch mods.aoc.v928_fix=false)')
      return
   end
   local ok, err = pcall(function() V928._wrap(radiant.mods.require('stonehearth.services.server.combat.combat_service')) end)
   if not ok then
      log:always('PATCH v928_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v928', _c) end)
   log:always('PATCH v928_fix INSTALLED (combat action choice builds its candidate list only for two or more options; on in MP too)')
end

return V928
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b3104eb4
