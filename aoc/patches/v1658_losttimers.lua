--[[
   V-1658 Visitors that should leave do so after a save is loaded (gate v1658_fix, default on; kill switch
   mods.aoc.v1658_fix=false; server; the travelling shop without ACE too, MPGate first).

   A timer in the calendar is saved, but a plain Lua function in it is not: TimerController comes back without its
   function and TimeTracker drops it unfired (radiant time_tracker_controller.lua set_now, timer_controller.lua
   is_active). The game gives most timers their function again on load with timer:bind. These owners never do:
     ACE's summoned creatures (summon_component.lua:26-28): spiderlings, tornados and the bosses' skeletons and bats
       stay for good when the game was saved while they were there;
     the four visiting kittens (jacko_script.lua:18, koda_script.lua:19, ACE's mila_script.lua:18 and
       teddy_script.lua:19): any save in their four or seven days and they never go home;
     the trader's shop notice (shop_encounter.lua:34-37): it stays on the board, and the next trader waits for it.

   Fix: after the owner's own post_activate, a saved timer without a function gets the function its owner gave it when it
   was made. One whose hour passed in an earlier session is no longer in the calendar: it gets a new, short one.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1658'))
local _installed = false
local _c = { bound = 0, renewed = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local KITTIES = '.data.gm.campaigns.kitties.arcs.trigger.kitties.encounters.'

local function despawn(self)
   return function() self:_despawn() end
end

-- owner class -> the saved field, the duration of a renewed timer, and the function its owner made the timer with
V.OWNERS = {
   { key = 'jacko', module = 'stonehearth' .. KITTIES .. 'jacko_script', field = 'despawn_timer', late = '30m', needs = '_despawn', fn = despawn },
   { key = 'koda', module = 'stonehearth' .. KITTIES .. 'koda_script', field = 'despawn_timer', late = '30m', needs = '_despawn', fn = despawn },
   { key = 'mila', module = 'stonehearth_ace' .. KITTIES .. 'mila_script', field = 'despawn_timer', late = '30m', needs = '_despawn', fn = despawn, ace = true },
   { key = 'teddy', module = 'stonehearth_ace' .. KITTIES .. 'teddy_script', field = 'despawn_timer', late = '30m', needs = '_despawn', fn = despawn, ace = true },
   { key = 'summon', module = 'stonehearth_ace.components.summon.summon_component', field = '_despawn_timer', late = '10m', needs = '_link_to_summoner', ace = true,
      fn = function(self)
         return function()
            stonehearth.ai:inject_ai(self._entity, { actions = { 'stonehearth_ace:actions:combat:despawn_summon' } })
         end
      end },
   { key = 'shop', module = 'stonehearth.services.server.game_master.controllers.encounters.shop_encounter', field = '_leave_timer', late = '12h', needs = '_destroy_node',
      fn = function(self)
         return function()
            local ctx = self._sv.ctx
            ctx.arc:trigger_next_encounter(ctx)
            self:_destroy_node()
         end
      end },
}

V._deps = {
   now = function() return stonehearth.calendar:get_elapsed_time() end,
   renew = function(late, fn) return stonehearth.calendar:set_persistent_timer('AOC leave after loading', late, fn) end,
   has_ace = function() return rawget(_G, 'stonehearth_ace') ~= nil end,
}

function V._restore(self, owner)
   local sv = self._sv
   local timer = sv and sv[owner.field]
   if type(timer) ~= 'table' and type(timer) ~= 'userdata' then return end
   if type(timer.is_active) ~= 'function' then return end
   -- a timer that had fired when the game was saved comes back as a dead stub: every method answers with nothing
   local active, expires = (timer:is_active()), (timer:get_expire_time())
   if active then return end
   local fn = owner.fn(self)
   if type(expires) == 'number' and expires > V._deps.now() then
      timer:bind(fn)
      _c.bound = _c.bound + 1
   else
      sv[owner.field] = V._deps.renew(owner.late, fn)
      _c.renewed = _c.renewed + 1
   end
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1658 DELIVERED #1 a saved leave timer has its function again (%s)', owner.key) end)
   end
end

function V._install(C, owner)
   assert(type(C) == 'table', 'the class is missing')
   assert(rawget(C, '_aoc_v1658') == nil, 'already patched')
   assert(type(C[owner.needs]) == 'function', owner.needs .. ' is missing')
   local old = C.post_activate
   assert(old == nil or type(old) == 'function', 'post_activate is not a function')
   rawset(C, '_aoc_v1658', true)
   C.post_activate = function(self, ...)
      if old then old(self, ...) end
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return
      end
      local ok, err = pcall(V._restore, self, owner)
      if not ok then
         _c.faults = _c.faults + 1
         if _c.faults == 1 then log:always('V1658 a saved leave timer was left alone (%s): %s', owner.key, tostring(err)) end
      end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1658_fix', true) == false then
      log:always('PATCH v1658_fix SKIPPED (kill switch mods.aoc.v1658_fix=false)')
      return
   end
   local done, left = {}, {}
   local ace = V._deps.has_ace()
   for _, owner in ipairs(V.OWNERS) do
      if ace or not owner.ace then
         local ok, err = pcall(function() V._install(radiant.mods.require(owner.module), owner) end)
         if ok then table.insert(done, owner.key) else table.insert(left, owner.key .. ': ' .. tostring(err)) end
      end
   end
   if #done > 0 then pcall(function() require('lib.perf_counters').register('v1658', _c) end) end
   log:always('PATCH v1658_fix %s', #done > 0 and ('INSTALLED (saved leave timers: ' .. table.concat(done, ', ') .. (#left > 0 and ('; left alone ' .. table.concat(left, '; ')) or '') .. ')')
      or ('SKIPPED err=' .. table.concat(left, '; ')))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c721b8f6
