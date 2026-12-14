--[[
   V-405 assault-timer reuse (gate v405_fix, default ON). Every
   begin_assault destroys and recreates the 20 s recently-attacked
   timer; the dead entry stays in the TimeTracker bucket until reached
   (up to ~1000 dead entries in a 20 s storm window). Contract form
   (VERIFIED V-405): when the handle is ACTIVE, reuse it via the
   first-party NonPersistentTimer:reset(calendar:get_elapsed_time())
   -- the same API ConversationManager uses -- which preserves the
   exact deadline semantics (expire = now + duration = last assault
   + 20 s). Create on nil/inactive, clear the field in the callback,
   destroy/clear on component destroy. Event order, pause/speed and
   the true/false sequence are unchanged.
]]

local V405 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v405'))
local _installed = false
local _c = { reused = 0, created = 0, reset_fallback = 0, err = 0 }
V405.counters = _c

local function _install()
   local CSC = radiant.mods.require('stonehearth.components.combat_state.combat_state_component')
   assert(type(CSC) == 'table', 'CombatStateComponent missing')
   assert(rawget(CSC, '_sperf_v405') == nil, 'already patched')
   local old = CSC.add_assault_event
   assert(type(old) == 'function', 'add_assault_event missing')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('combat_state_component', 1, true)
      and d.linedefined == 150 and d.lastlinedefined == 167,
      'add_assault_event drifted: ' .. tostring(d.linedefined) .. '-'
         .. tostring(d.lastlinedefined))
   CSC._sperf_v405 = true

   -- Line-locked replica of :150-167 with timer reuse. Every stock
   -- side effect is kept in the stock order; only the destroy+create
   -- pair becomes a reset when the handle is still live.
   CSC.add_assault_event = function(self, context)
      self._log:debug('adding assult event (attacker:%s target:%s)', context.attacker, context.target)
      table.insert(self._assault_events, context)
      self.__saved_variables:mark_changed()

      if not self._recently_attacked then
         self._recently_attacked = true
         radiant.events.trigger_async(self._entity, 'stonehearth:combat:recently_attacked_changed')
      end

      local t = self._clear_recently_attacked_timer
      if t ~= nil and self._sperf405_live then
         local okR = pcall(function()
            t:reset(stonehearth.calendar:get_elapsed_time())
         end)
         if okR then
            _c.reused = _c.reused + 1
            return
         end
         _c.reset_fallback = _c.reset_fallback + 1
      end
      if t ~= nil then
         pcall(function() t:destroy() end)
      end
      local delay = stonehearth.constants.combat.SECONDS_BEFORE_CLEARING_RECENTLY_ATTACKED * 1000
      self._sperf405_live = true
      _c.created = _c.created + 1
      self._clear_recently_attacked_timer = stonehearth.combat:set_timer('clear recently attacked', delay, function()
            self._sperf405_live = false
            self._clear_recently_attacked_timer = nil
            self._recently_attacked = false
            radiant.events.trigger_async(self._entity, 'stonehearth:combat:recently_attacked_changed')
         end)
   end

   -- Contract: destroy/clear on component destroy (unclasslib renames
   -- user destroy to __user_destroy). Wrap only when the expected
   -- shape exists; otherwise report the deviation openly.
   local old_destroy = rawget(CSC, '__user_destroy')
   local destroy_note = 'no __user_destroy (timer left to stock lifecycle)'
   if type(old_destroy) == 'function' then
      CSC.__user_destroy = function(self, ...)
         pcall(function()
            if self._clear_recently_attacked_timer then
               self._clear_recently_attacked_timer:destroy()
               self._clear_recently_attacked_timer = nil
            end
            self._sperf405_live = false
         end)
         return old_destroy(self, ...)
      end
      destroy_note = 'destroy hooked'
   end

   log:always('PATCH v405_fix INSTALLED (assault timer reuse via first-party reset; %s)', destroy_note)
end

function V405.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v405_fix', true) ~= true then
      log:always('PATCH v405_fix SKIPPED (explicit off via mods.aoc.v405_fix)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v405_fix SKIPPED err=' .. tostring(err))
   end
end

return V405
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 83f6d86f
