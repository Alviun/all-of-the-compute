--[[
   V-965 An idle worker hears about a restock errand whose consider lease ran out (gate v965_fix, default OFF; server,
   MPGate first). Refuted in c113 (Ottoman, speed 1, 12-minute census windows): 218 wakes changed neither idle share
   (7.6 % fix, 6.0 % control) nor restock starts (139 / 146). A lapsed lease is not an abandoned errand: its executor
   is still thinking (pathfinding) and the lapse only lets others consider it too, so a wake adds parallel considers.

   take_errand_to_consider (ACE restock_director.lua:141-189) gives the chosen errand to its worker with a lease of
   ERRAND_CONSIDER_LEASE_DURATION_MS (1 000 ms, :181-185). A worker that found no errand waits only for
   'stonehearth:restock:errand_available' (execute_restock_errand_action.lua:64-75), which a new errand and
   give_up_on_errand (:191-198) send. When a lease runs out without the errand starting, nothing is sent although the
   errand can be taken again (:147). Ottoman, speed 1 (idle census c112): in 95 of 389 samples of idle eligible citizens
   an errand they could take and reach was waiting, 91 of them behind a lapsed lease.

   Fix: a pass-through wrapper on the live take_errand_to_consider notes each lease it hands out; when the lease has run
   out and the errand is still unstarted with that same lease, errand_available is sent for it once, as a give-up would.
   One wake per errand per WAKE_GAP_MS, so a hanging errand does not pull idle workers in turn. The check runs on the
   game loop only while a lease is pending. Leases, scores, the order of errands and every decision are ACE's.
]]

local MPGate = require 'lib.mp_gate'

local V965 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v965'))
local _installed = false
local _c = { leases = 0, wakes = 0, started = 0, given_up = 0, gone = 0, refreshed = 0, held_back = 0, mp = 0, faults = 0,
             delivered = 0 }
V965.counters = _c
V965.WAKE_GAP_MS = 30000

local CLASS = 'stonehearth.services.server.inventory.restock_director'
local SRC = 'stonehearth_ace/services/server/inventory/restock_director.lua'
local PINS = {
   take_errand_to_consider = { SRC, 141, 189, '4f2681cd:1850' },
   give_up_on_errand = { SRC, 191, 198, '34326fdf:426' },
   try_start_errand = { SRC, 207, 222, 'b9bc5ef5:582' },
}
local EVENT = 'stonehearth:restock:errand_available'

local _pending = setmetatable({}, { __mode = 'k' })   -- director -> { [errand_id] = { expiry, executor } }
local _woken = setmetatable({}, { __mode = 'k' })     -- director -> { [errand_id] = gamestate ms of the last wake }
local _loop = nil

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- one pass over the pending leases; returns true while any remain
function V965.tick(now)
   local any = false
   for dir, list in pairs(_pending) do
      local errands = rawget(dir, '_errands') or {}
      for id, rec in pairs(list) do
         local errand = errands[id]
         if not errand then
            list[id] = nil
            _c.gone = _c.gone + 1
         elseif errand.executor == nil then
            list[id] = nil
            _c.given_up = _c.given_up + 1
         elseif errand.lease_expiry == nil then
            list[id] = nil
            _c.started = _c.started + 1
         elseif errand.lease_expiry ~= rec.expiry or errand.executor ~= rec.executor then
            list[id] = nil
            _c.refreshed = _c.refreshed + 1
         elseif rec.expiry <= now then
            list[id] = nil
            local w = _woken[dir]
            if not w then w = {}; _woken[dir] = w end
            if w[id] and now - w[id] < V965.WAKE_GAP_MS then
               _c.held_back = _c.held_back + 1
            else
               w[id] = now
               _c.wakes = _c.wakes + 1
               radiant.events.trigger_async(dir, EVENT, id)
               if _c.delivered == 0 then
                  _c.delivered = 1
                  log:always('V965 DELIVERED #1 a restock errand whose consider lease ran out was offered to idle workers again')
               end
            end
         else
            any = true
         end
      end
      if not next(list) then _pending[dir] = nil end
   end
   return any
end

local function _arm()
   if _loop then return end
   _loop = radiant.on_game_loop('aoc v965 lease wake', function()
      local ok, any = pcall(V965.tick, radiant.gamestate.now())
      if not ok then _c.faults = _c.faults + 1 end
      if not ok or not any then
         if _loop then _loop:destroy(); _loop = nil end
      end
   end)
end

function V965._wrap(orig)
   return function(self, entity, ...)
      local id, errand, score = orig(self, entity, ...)
      if id and errand and not MPGate.latched() then
         local ok = pcall(function()
            if errand.executor == entity and errand.lease_expiry then
               local list = _pending[self]
               if not list then list = {}; _pending[self] = list end
               list[id] = { expiry = errand.lease_expiry, executor = entity }
               _c.leases = _c.leases + 1
               _arm()
            end
         end)
         if not ok then _c.faults = _c.faults + 1 end
      elseif id and MPGate.latched() then
         _c.mp = _c.mp + 1
      end
      return id, errand, score
   end
end

function V965._install(RD)
   assert(type(RD) == 'table', 'RestockDirector missing')
   assert(rawget(RD, '_aoc_v965') == nil, 'already patched')
   for name, pin in pairs(PINS) do
      local ok, why = _matches(rawget(RD, name), pin)
      assert(ok, name .. ' is not the pinned ACE body: ' .. tostring(why))
   end
   assert(type(radiant.on_game_loop) == 'function' and type(radiant.events.trigger_async) == 'function', 'event surface missing')
   local orig = rawget(RD, 'take_errand_to_consider')
   RD._aoc_v965 = true
   RD.take_errand_to_consider = V965._wrap(orig)
end

function V965.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v965_fix', false) ~= true then
      log:always('PATCH v965_fix SKIPPED (default off; mods.aoc.v965_fix=true installs it)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      V965._install(radiant.mods.require(CLASS))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v965', _c) end) end
   log:always('PATCH v965_fix %s', ok and 'INSTALLED (a restock errand whose consider lease ran out is offered to idle workers again)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V965
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 099fa577
