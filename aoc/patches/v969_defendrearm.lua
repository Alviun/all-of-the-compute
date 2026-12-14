--[[
   V-969 A defender whose scheduled defense was against a cancelled attack listens for the next one again (gate v969_fix,
   default on since its fix/control cells c123; kill switch mods.aoc.v969_fix=false; server, MPGate first).

   DefendMelee (defend_melee_action.lua) destroys its assault listener once it finds a defense (_on_assault :68-85) and
   _schedule_defense (:87-112) marks the defense scheduled and, when the impact is far enough away, arms a combat timer.
   When that timer fires after the attack was cancelled (AttackMeleeAdjacent:stop -> CombatService:end_assault :33-43
   sets assault_active=false), _on_defense_timer_fired (:114-124) does nothing: no think output, the scheduled flag stays
   set and no listener is restored, so this thinking cycle ignores later attacks until something restarts it. ACE
   replaces only DefendMelee.run.

   Fix: after the stock callback, on that cancelled branch only, the consumed timer and the old schedule are retired and
   the attacks still pending on the defender (CombatService:get_assault_events) are offered to the stock _on_assault in
   stock order, as start_thinking (:24-33) does; if none schedules a defense the stock listener is restored. Choice,
   timing, cooldowns, rolls and the active-attack path are stock.
]]

local MPGate = require 'lib.mp_gate'

local V969 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v969'))
local _installed = false
local _c = { fired = 0, cancelled = 0, rescheduled = 0, relistened = 0, mp = 0, faults = 0, delivered = 0 }
V969.counters = _c
V969._cell_active = false

local CLASS = 'stonehearth.ai.actions.combat.defend_melee_action'
local SRC = 'stonehearth/ai/actions/combat/defend_melee_action.lua'
local PINS = {
   _on_defense_timer_fired = { SRC, 114, 124, '1e05bdcc:552' },
   _on_assault = { SRC, 68, 85, '99344baa:764' },
   _schedule_defense = { SRC, 87, 112, '283fad62:1252' },
   _add_assault_listener = { SRC, 46, 50, '491ec4f3:483' },
   _destroy_defense_timer = { SRC, 60, 66, '5f7f2897:282' },
}

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- the cancelled branch: retire the spent schedule and look again, as start_thinking does
function V969._rearm(self)
   self:_destroy_defense_timer()
   self._defense_scheduled = false
   self._assault_context, self._defend_info = nil, nil
   for _, assault_context in pairs(stonehearth.combat:get_assault_events(self._entity) or {}) do
      self:_on_assault(assault_context)
      if self._defense_scheduled then
         _c.rescheduled = _c.rescheduled + 1
         return
      end
   end
   if not self._assault_listener then
      self:_add_assault_listener()
      _c.relistened = _c.relistened + 1
   end
end

function V969._wrap(orig)
   return function(self, ...)
      local ctx = self._assault_context
      local r = orig(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return r
      end
      _c.fired = _c.fired + 1
      -- stock acted (active attack) or had nothing to act on
      if not (ctx and ctx.assault_active == false and self._entity and self._entity:is_valid()) then return r end
      if self._defense_scheduled ~= true or not rawequal(self._assault_context, ctx) then return r end
      _c.cancelled = _c.cancelled + 1
      local ok = pcall(V969._rearm, self)
      if not ok then _c.faults = _c.faults + 1 end
      if ok and not V969._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V969 DELIVERED #1 a defender whose attack was cancelled listened for the next attack again') end)
      end
      return r
   end
end

function V969._install(C)
   assert(type(C) == 'table' and C.does == 'stonehearth:combat:defend', 'DefendMelee missing')
   assert(rawget(C, '_aoc_v969') == nil, 'already patched')
   for name, pin in pairs(PINS) do
      local ok, why = _matches(rawget(C, name), pin)
      assert(ok, name .. ' is not the pinned stock body: ' .. tostring(why))
   end
   assert(type(stonehearth.combat) == 'table' and type(stonehearth.combat.get_assault_events) == 'function', 'CombatService surface missing')
   C._aoc_v969 = true
   C._on_defense_timer_fired = V969._wrap(rawget(C, '_on_defense_timer_fired'))
end

function V969.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v969_fix', true) == false then
      log:always('PATCH v969_fix SKIPPED (kill switch mods.aoc.v969_fix=false)')
      return
   end
   local ok, err = pcall(function() V969._install(radiant.mods.require(CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v969', _c) end) end
   log:always('PATCH v969_fix %s', ok and 'INSTALLED (a defender whose attack was cancelled listens for the next attack again)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V969
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e9b033de
