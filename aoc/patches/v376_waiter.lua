--[[
   V-376 global-attack-cooldown waiter rearm (gate v376_fix, default
   OFF; G-596's exact contract).

   Stock WaitForGlobalAttackCooldown:start_thinking arms ONE timer
   for the remaining cooldown. If the cooldown was extended while
   waiting (spells/effects legitimately do this), the timer body only
   logs 'Aborting attack ... still not expired' and stops -- no
   rearm, no think output, no other wake path. The attack task then
   stalls until an order/target change tears it down. Archive census:
   6,332 exact stalls across 140 content-unique logs.

   Fix, nothing else: keep the no-cooldown fastpath; own exactly one
   timer; on fire null the handle FIRST, re-query the cooldown;
   expired -> exactly one ai:set_think_output(); still active ->
   recompute remaining and rearm exactly one timer. stop_thinking
   stays stock (it already destroys self._timer, which is always the
   single live handle). Cooldown length, aggro, amenity, targeting,
   order, priority, projectile, damage and RNG are untouched.
   Unknown/foreign body skips to stock.

   Built as a pure factory so the cell drives the SHIPPED semantics
   with synthetic state/timer/ai seams.
]]

local V376 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v376'))
local _installed = false

local _c = { fastpath = 0, waits = 0, expired_outputs = 0,
             rearms = 0, err = 0 }
V376.counters = _c

local EPSILON = 0.000001
local REARM_LOG_CAP = 10

-- deps: get_state(entity) -> state (in_cooldown/get_cooldown_end_time),
--       set_timer(name, duration, fn) -> handle{destroy},
--       now() -> game ms
function V376._mk_start_thinking(deps)
   return function(self, ai, entity, args)
      local state = deps.get_state(entity)
      if not state:in_cooldown('global_attack_recovery') then
         _c.fastpath = _c.fastpath + 1
         ai:set_think_output()
         return
      end
      _c.waits = _c.waits + 1
      local function arm()
         local end_time = state:get_cooldown_end_time('global_attack_recovery')
         local time_remaining = end_time - deps.now()
         local duration = time_remaining + EPSILON
         self._timer = deps.set_timer('WaitForGlobalAttackCooldown attack recover', duration, function()
            -- Null the handle BEFORE any outcome so stop_thinking can
            -- never destroy a consumed handle and the rearm below is
            -- always the single live timer.
            self._timer = nil
            if not state:in_cooldown('global_attack_recovery') then
               _c.expired_outputs = _c.expired_outputs + 1
               ai:set_think_output()
               return
            end
            -- Extended cooldown: the stock stall point. Rearm for the
            -- recomputed remainder instead of abandoning the task.
            _c.rearms = _c.rearms + 1
            if _c.rearms <= REARM_LOG_CAP then
               log:always('V376 REARM #%d entity=%s (cooldown forlangd; stock hade strandat har)',
                  _c.rearms, tostring(entity))
            end
            arm()
         end)
      end
      arm()
   end
end

local function _install()
   local A = radiant.mods.require('stonehearth.ai.actions.combat.wait_for_global_attack_cooldown_action')
   assert(type(A) == 'table', 'waiter saknas')
   assert(rawget(A, '_sperf_v376') == nil, 'already patched')
   local st = A.start_thinking
   local sp = A.stop_thinking
   assert(type(st) == 'function' and type(sp) == 'function', 'thinkytor saknas')
   -- Exact owner: the stock body in the stock file, whole span.
   -- G-602-class repair: short_src is TRUNCATED and rejected real
   -- stock in R29's normal boot (the cell passed while the fix
   -- SKIPPED -- a false green). d.source carries the full path.
   local suffix = 'stonehearth/ai/actions/combat/wait_for_global_attack_cooldown_action.lua'
   local function _owner_ok(fn2)
      local d2 = debug.getinfo(fn2, 'S')
      local src = tostring(d2.source):gsub('^@', ''):gsub('\\', '/'):lower()
      return src:sub(-#suffix) == suffix, d2
   end
   local ok_st, d = _owner_ok(st)
   assert(ok_st and d.linedefined == 12 and d.lastlinedefined == 34,
      'start_thinking foreign: ' .. tostring(d.source) .. ':' .. tostring(d.linedefined))
   local ok_sp = _owner_ok(sp)
   assert(ok_sp, 'stop_thinking foreign')
   A._sperf_v376 = true

   A.start_thinking = V376._mk_start_thinking({
      get_state = function(entity) return stonehearth.combat:get_combat_state(entity) end,
      set_timer = function(name, duration, fn)
         return stonehearth.combat:set_timer(name, duration, fn)
      end,
      now = function() return radiant.gamestate.now() end,
   })

   log:always('PATCH v376_fix INSTALLED (cooldown waiter re-arms on extension; exactly one timer, one output)')
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      log:always('V376FIX FINAL fastpath=%d waits=%d expired_outputs=%d rearms=%d err=%d',
         _c.fastpath, _c.waits, _c.expired_outputs, _c.rearms, _c.err)
   end)
end

function V376.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON since R-376/FIX (G-740): ten delivered combat rearms in the
   -- player lane (drone fight), 0 error blocks. Explicit false = kill switch.
   if radiant.util.get_config('v376_fix', true) ~= true then
      log:always('PATCH v376_fix SKIPPED (gate off)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v376_fix SKIPPED err=' .. tostring(err))
   end
end

return V376
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1e1ad366
