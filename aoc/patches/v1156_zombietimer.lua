--[[
   V-1156 (gate v1156_fix, default on; kill switch mods.aoc.v1156_fix=false; server; MP runs stock via lib.mp_gate).
   "radiant/modules/commons.lua:205: unrestored datastore in binding (probably a zombie controller?) fn:
   _on_timer_expire, fields: departing," after a load (0.96.8 and 0.96.9 players, six installs): a saved timer whose
   callback is bound to a controller that was not restored (a raid's timeout observer).

   Stock TimerController:fire (radiant/controllers/timer_controller.lua:58-83) advances a repeating timer or clears a
   one-shot's callback (:66-72) and then calls radiant.invoke (commons.lua:179-223), which raises at :205 when the
   bound object has get_data but not the bound method. The tracker's dispatch reports the error; the timer is left
   exactly as :66-72 made it (fire's last lines are not reached, and for a one-shot they would change nothing).

   Guard outside the pinned fire, or outside AOC's own wrapper on it (V-049): a callback that is a binding to such an
   object, tested with invoke's own conditions in invoke's order (:192-196), takes fire's steps :66-72 and returns. The
   timer's state is the one stock leaves; only the call that can do nothing but raise is left out. Every other
   callback goes to the body untouched, and so does a binding whose tests themselves raise (stock does :66-72
   before invoke raises). One bounded `V1156 DELIVERED #1` outside a cell.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1156'))
local _installed = false
local _wrapped = false
local _c = { one_shot = 0, repeating = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN_FIRE = { 'radiant/controllers/timer_controller.lua', 58, 83, '836537fb:793' }

V._deps = {
   body_hash = function(fn) return require('patches.v760_timerreason').body_hash(fn) end,
}

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _aoc_owned(fn)
   return type(fn) == 'function' and _src(fn):find('aoc/patches/', 1, true) ~= nil
end

-- invoke's own tests in its own order (commons.lua:192-196)
local function _unrestored(fn)
   local obj = fn.obj
   return (obj and not obj[fn.fn] and obj.get_data) and true or false
end

function V.wrap_fire(inner)
   return function(self, now)
      local sv = self._sv
      local fn = sv._fn
      if type(fn) == 'table' then
         -- a test that raises goes to the body, which does its bookkeeping before invoke raises the same error
         local ok, unrestored = pcall(_unrestored, fn)
         if ok and unrestored and not MPGate.latched() then
            if sv._repeating then
               sv._expire_time = now + sv._duration
               _c.repeating = _c.repeating + 1
            else
               sv._fn = nil
               _c.one_shot = _c.one_shot + 1
            end
            self.__saved_variables:mark_changed()
            if not V._cell_active and _c.delivered == 0 then
               _c.delivered = 1
               pcall(function()
                  log:always('V1156 DELIVERED #1 a saved timer bound to a controller that was not restored (%s) ended without the game\'s error', tostring(fn.fn))
               end)
            end
            return
         end
      end
      return inner(self, now)
   end
end

function V.install_fire(TC)
   assert(type(TC) == 'table' and rawget(TC, '_aoc_v1156') == nil, 'class missing or already patched')
   local live = rawget(TC, 'fire')
   local ok, why = _pinned(live, V.PIN_FIRE)
   assert(ok or _aoc_owned(live), 'fire is neither the pinned stock body nor an AOC wrapper: ' .. tostring(why))
   rawset(TC, '_aoc_v1156', true)
   TC.fire = V.wrap_fire(live)
   return ok and 'stock' or 'aoc'
end

function V.state()
   return { installed = _wrapped and 1 or 0, one_shot = _c.one_shot, repeating = _c.repeating, delivered = _c.delivered }
end

function V._reset()
   _installed, _wrapped = false, false
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1156_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1156_fix', true) == false then
      log:always('PATCH v1156_fix SKIPPED (kill switch mods.aoc.v1156_fix=false)')
      return
   end
   local ok, under = pcall(function() return V.install_fire(radiant.mods.require('radiant.controllers.timer_controller')) end)
   if not ok then
      log:always('PATCH v1156_fix SKIPPED err=%s', tostring(under))
      return
   end
   _wrapped = true
   pcall(function() require('lib.perf_counters').register('v1156', _c) end)
   log:always('PATCH v1156_fix INSTALLED (a saved timer bound to a controller that was not restored ends without the game\'s error; outside %s; MP runs stock)',
      under == 'stock' and 'the pinned stock fire' or 'AOC\'s own fire wrapper')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d84556a0
