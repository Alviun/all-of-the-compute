--[[
   V-1618 (Minne/livscykel; default on, kill switch mods.aoc.v1618_fix=false; server).

   EffectTracks sets no completion timer when a track has no end: a light track counts as endless unless it says
   loop=false (radiant/modules/effects/effect_tracks.lua:116-120), and a track with loop=true is endless even with an
   end_time (:140-146). The four lightning bolts' light omits loop and the single-target heal's sparkles loop, so these
   effects never finish: the storm's transient anchor waits for set_finished_cb to be destroyed (thunderstorm.lua:106-112,
   titanstorm.lua:371-376, ACE's ace_thunderstorm) and stays, and the heal stays on the figure
   (execute_heal_action.lua:105). Rhekholm's save holds 87 such anchors and 40 heals, 23 on one figure (Codex G-1524).

   Fix: a wrapper on the live EffectManager._add_effect (V-642's live class; V-1120 accepts an AOC wrapper there and
   V-1119 wraps on top). For exactly these five effects, when the game set no completion timer, the effect gets the
   length its own tracks give (bolts 6 000 ms, the sound; the heal 2 000 ms, its last sparkle) on the game's timer slot
   (_finish_timer, which _cleanup cancels on a stop), and the timer runs the game's own completion (:168-186): not
   running, cleanup when cleanup_on_finish, then finished_cb. The length is read from the file at install; a file whose
   tracks are not that shape (an end missing, an unknown track type, a light the game times itself) is left alone, as
   is ACE's strong heal, whose sparkles have no end at all. MP latch keeps the game's behaviour.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1618'))

V.NAMES = {
   ['stonehearth:effects:lightning_effect'] = 'bolts',
   ['stonehearth:effects:lightning_effect2'] = 'bolts',
   ['stonehearth:effects:lightning_effect:corrupted'] = 'bolts',
   ['stonehearth:effects:lightning_effect2:corrupted'] = 'bolts',
   ['stonehearth:effects:heal:single_target'] = 'heals',
}

local _installed, _on = false, false
local _armed = {}   -- effect name -> length in game ms
V.armed = _armed
local _c = { bolts = 0, heals = 0, finished = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V._deps = {
   load_json = function(name) return radiant.resources.load_json(name, true, false) end,
   set_timer = function(reason, ms, fn) return radiant.gamestate.set_timer(reason, ms, fn) end,
   live_class = function() return require('patches.v642_animmeta').live_manager_class() end,
}

-- The length an effect's tracks give when nothing loops forever, or nil when the file is not that shape or the game
-- already times it.
function V.length(j)
   if type(j) ~= 'table' or type(j.tracks) ~= 'table' then return nil end
   local len, endless = 0, false
   for _, t in pairs(j.tracks) do
      if type(t) ~= 'table' then return nil end
      local ty = t.type
      if ty == 'cubemitter' then
         if type(t.end_time) ~= 'number' then return nil end
         if t.loop then endless = true end
         len = math.max(len, t.end_time)
      elseif ty == 'light' then
         if t.loop == false or t.duration ~= nil or t.end_time ~= nil then return nil end
         endless = true
      elseif ty == 'sound_effect' then
         if t.loop then return nil end
         local d = t.end_time or (type(t.duration) == 'number' and ((t.start_time or 0) + t.duration)) or nil
         if type(d) ~= 'number' then return nil end
         len = math.max(len, d)
      else
         return nil
      end
   end
   if not endless or len <= 0 then return nil end
   return math.floor(len)
end

-- the game's completion of an effect (effect_tracks.lua:168-186)
function V.finish(eff)
   eff._finish_timer = nil
   if eff._running then
      eff._running = false
      _c.finished = _c.finished + 1
      if eff._cleanup_on_finish then
         eff:_cleanup()
      end
      local cb = eff._finished_cb
      if cb then
         cb()
      end
   end
end

function V.wrap(orig)
   return function(self, name, when, trigger_handler, args)
      local eff = orig(self, name, when, trigger_handler, args)
      local len = _on and _armed[name]
      if len and type(eff) == 'table' and rawget(eff, '_finish_timer') == nil and rawget(eff, '_running') == true then
         if MPGate.latched() then
            _c.mp = _c.mp + 1
         else
            local ok = pcall(function()
               eff._finish_timer = V._deps.set_timer('aoc v1618 ' .. tostring(name), len, function() V.finish(eff) end)
            end)
            if ok then
               local kind = V.NAMES[name]
               _c[kind] = _c[kind] + 1
               if _c.delivered == 0 and not V._cell_active then
                  _c.delivered = 1
                  pcall(function() log:always('V1618 DELIVERED #1 %s ends after %d game-ms instead of never', tostring(name), len) end)
               end
            else
               _c.faults = _c.faults + 1
            end
         end
      end
      return eff
   end
end

local function _install()
   local n = 0
   for name in pairs(V.NAMES) do
      local ok, len = pcall(function() return V.length(V._deps.load_json(name)) end)
      if ok and len then _armed[name] = len; n = n + 1 end
   end
   assert(n > 0, 'no effect has the known shape')
   local M = V._deps.live_class()
   assert(type(M) == 'table' and rawget(M, '_aoc_v1618') == nil, 'EffectManager class missing or already patched')
   local orig = rawget(M, '_add_effect')
   assert(type(orig) == 'function', '_add_effect missing')
   rawset(M, '_aoc_v1618', true)
   rawset(M, '_add_effect', V.wrap(orig))
   _on = true
   return n
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1618_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1618_fix', true) == false then
      log:always('PATCH v1618_fix SKIPPED (kill switch mods.aoc.v1618_fix=false)')
      return
   end
   local ok, n = pcall(_install)
   if not ok then
      _on = false
      log:always('PATCH v1618_fix SKIPPED err=%s', tostring(n))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1618', _c) end)
   log:always('PATCH v1618_fix INSTALLED (%d lightning and heal effects that the game never ends get the length of their own tracks; MP keeps the game\'s behaviour)', n)
end

function V.on() return _on end

function V._reset()
   _installed, _on = false, false
   for k in pairs(_armed) do _armed[k] = nil end
   for k in pairs(_c) do _c[k] = 0 end
   V._cell_active = false
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 37007348
