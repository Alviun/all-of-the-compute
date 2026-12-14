--[[
   V-527 (server; kill switch mods.aoc.v527_fix): a delayed effect's server timers count from the effect's start.

   EffectManager:start_exact_effect (effect_manager.lua:134-145) hands the engine start_time = now + delay, so the
   client starts the effect that much later, but EffectTracks:__init (effect_tracks.lua:16-191) sets its trigger timers
   (:107) and its finish timer (:167) relative to now. The two delayed callers in the game and ACE are the melee hit
   effect on the target (delay = the weapon's time_to_impact, about half a second) and the melee defense (at most about
   200 ms). With cleanup_on_finish the server removes the hit effect 1000 - time_to_impact ms after the client started
   it, and the engine's PlaySoundEffectTrack stops a sound still playing when its track goes, so ACE's longer hit
   sounds were cut at about 0.47 s; a defense ended on the server up to its delay before its animation.

   Fix: after the constructor (the base body, or V-642's copy of it) has run with start_time > now, each of the
   effect's own timers is moved later by the delay with the timer's own reset: reset(start_time) sets its expire time
   to start_time + its duration (NonPersistentTimer, a native class in the game; the TimeTracker re-queues an active
   timer that is not yet due, time_tracker_controller.lua:78-96). The timer object and its callback stay the same; a
   timer whose expire time does not read back as moved is put back and counted.
   Zero or negative delay, physics blink, an effect without a finish timer (a looping one) and a timer of unknown
   shape keep the game's timing. Multiplayer latch first: the game's timing.
]]

local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v527'))

local V = {}
local _installed = false
local _c = { delayed = 0, moved = 0, triggers = 0, kept = 0, unknown = 0, faults = 0 }
V.counters = _c
V.on = false
V.PIN = { 'modules/effects/effect_tracks.lua', 16, 191, '4e248abf:5397' }   -- the base __init (also V-642's pin)
V.MAX_DELAY = 60000
V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   now = function() return radiant.gamestate.now() end,
   set_timer = function(reason, duration, fn) return radiant.gamestate.set_timer(reason, duration, fn) end,
   blink = function() return rawget(_G, 'stonehearth') ~= nil and stonehearth.physics ~= nil and stonehearth.physics._blink == true end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

-- one of the effect's timers moved later by delay with its own reset; false when it is left (or put back) as it was
local function _move(t, delay, start_time)
   if t == nil then return false end
   local okb, before = pcall(function() return t:get_expire_time() end)
   if not okb or type(before) ~= 'number' then
      _c.unknown = _c.unknown + 1
      return false
   end
   local okr = pcall(function() t:reset(start_time) end)
   local oka, after = pcall(function() return t:get_expire_time() end)
   if okr and oka and type(after) == 'number' and math.abs(after - (before + delay)) < 0.5 then return true end
   _c.unknown = _c.unknown + 1
   return false
end

-- once, at install: a game timer's reset(x) must set its expire time to x + its duration (checked on a probe timer)
function V._probe_reset()
   local t = V._deps.set_timer('aoc v527 reset probe', 1000, function() end)
   local now = V._deps.now()
   local ok, exp = pcall(function() t:reset(now + 50); return t:get_expire_time() end)
   pcall(function() t:destroy() end)
   return ok and type(exp) == 'number' and math.abs(exp - (now + 1050)) < 0.5
end
V._move = _move

function V.shift(self, start_time)
   local now = V._deps.now()
   if type(start_time) ~= 'number' then return end
   local delay = start_time - now
   if not (delay > 0 and delay <= V.MAX_DELAY) then return end
   _c.delayed = _c.delayed + 1
   local ft = rawget(self, '_finish_timer')
   if ft == nil or V._deps.blink() then
      _c.kept = _c.kept + 1
      return
   end
   local ok, err = pcall(function()
      if _move(ft, delay, start_time) then _c.moved = _c.moved + 1 end
      local tt = rawget(self, '_trigger_timers')
      if type(tt) == 'table' then
         for i = 1, #tt do
            if _move(tt[i], delay, start_time) then _c.triggers = _c.triggers + 1 end
         end
      end
   end)
   if not ok then
      _c.faults = _c.faults + 1
      if _c.faults == 1 then pcall(function() log:always('V527 fault %s', tostring(err)) end) end
   end
end

function V.wrap_init(inner)
   return function(self, mgr, entity, effect_path, effect_name, start_time, ...)
      inner(self, mgr, entity, effect_path, effect_name, start_time, ...)   -- the base __init returns nothing
      if V.on and not MPGate.latched_for('v527_fix') then
         V.shift(self, start_time)
      end
   end
end

-- C: the live EffectTracks class; its __init is the pinned base body or V-642's wrapper of it
function V.install_on(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v527') == nil, 'class missing or already patched')
   local inner = rawget(C, '__init')
   assert(type(inner) == 'function', '__init missing')
   if rawget(C, '_aoc_v642') ~= true then
      local ok, why = _pinned(inner, V.PIN)
      assert(ok, 'EffectTracks:__init is neither the pinned base body nor V-642\'s: ' .. tostring(why))
   end
   assert(V._probe_reset(), 'a game timer\'s reset does not move its expire time as expected')
   rawset(C, '_aoc_v527', true)
   C.__init = V.wrap_init(inner)
   V.on = true
end

-- the live class from the first real effect a manager makes (V-642's discovery), then the one-shot wrapper goes
function V.arm(M)
   local orig = M._add_effect
   local done = false
   local w
   w = function(self, ...)
      local effect = orig(self, ...)
      if not done then
         local okc, cls = pcall(getmetatable, effect)
         if okc and type(cls) == 'table' and type(rawget(cls, '__init')) == 'function' and rawget(cls, 'get_reposition') ~= nil then
            done = true
            local oki, err = pcall(V.install_on, cls)
            log:always('PATCH v527_fix %s', oki and 'INSTALLED (a delayed effect\'s server timers count from its start, not from the call)'
                       or ('SKIPPED err=' .. tostring(err)))
            if rawget(M, '_add_effect') == w then M._add_effect = orig end
         end
      end
      return effect
   end
   M._add_effect = w
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v527_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v527_fix', true) == false then
      log:always('PATCH v527_fix SKIPPED (kill switch mods.aoc.v527_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local live = require('patches.v642_animmeta').live_manager_class
      assert(type(live) == 'function', 'the live class lookup is missing')
      V.arm(live())
   end)
   if not ok then log:always('PATCH v527_fix SKIPPED err=%s', tostring(err)) end
   pcall(function() require('lib.perf_counters').register('v527', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 599f475c
