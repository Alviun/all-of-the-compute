--[[
   V-464 census (gate mods.aoc.v464_census, default OFF; harness only).
   HitStun (hit_stun_action.lua, radiant.class returned directly): start_thinking
   writes the generation's ai/entity into shared self._ai; run starts the hit
   effect whose finished callback calls self._ai:resume() (:97-103); stop clears
   self._ai (:131-134). The open question (source cell: effect_prerun_crossgen=1):
   can an OLD generation's effect completion reach the NEXT generation's ai
   before that generation's run, and does it change state (a real Lua error
   'cannot call ai:resume() when action isn't running' would be the native
   branch). This wrapper numbers generations per action instance, marks run/stop,
   and re-installs the effect's finished callback with the SAME two-line stock
   body (`if self._ai then self._ai:resume() end`) preceded by counters: a
   completion that finds its instance in a newer generation than the one that
   started the effect, and whether that generation has run yet. The resume call
   stays unprotected, so a stock error still surfaces as an error block (the
   driver counts that text). Nothing else is changed.
]]

local V464 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v464census'))
local _installed = false
local _c = { thinks = 0, runs = 0, stops = 0, effects = 0, no_effect_timers = 0, completions = 0,
             completion_same_gen = 0, completion_crossgen = 0, completion_crossgen_prerun = 0,
             completion_no_ai = 0, nested = 0, err = 0 }
V464.counters = _c
local _st = setmetatable({}, { __mode = 'k' })   -- instance -> { gen, ran_gen }
local _last = setmetatable({}, { __mode = 'v' })  -- the instance whose run started last (the race cell reads its effect)
function V464.last() return _last[1] end

local function _state(self)
   local s = _st[self]
   if not s then s = { gen = 0, ran_gen = 0 }; _st[self] = s end
   return s
end

local function _install()
   local H = radiant.mods.require('stonehearth.ai.actions.combat.hit_stun_action')
   assert(type(H) == 'table', 'HitStun class missing')
   for _, n in ipairs({ 'start_thinking', 'run', 'stop', '_start_new_effect' }) do
      assert(type(H[n]) == 'function', n .. ' missing')
   end
   assert(rawget(H, '_aoc_v464') == nil, 'already censused')
   local function src(fn) local d = debug.getinfo(fn, 'S'); return tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) end
   V464.sources = { think = src(H.start_thinking), run = src(H.run), stop = src(H.stop), effect = src(H._start_new_effect) }
   H._aoc_v464 = true

   local old_think, old_run, old_stop, old_effect = H.start_thinking, H.run, H.stop, H._start_new_effect
   H.start_thinking = function(self, ai, entity, args)
      _c.thinks = _c.thinks + 1
      local s = _state(self)
      s.gen = s.gen + 1
      return old_think(self, ai, entity, args)
   end
   H.run = function(self, ai, entity, args)
      _c.runs = _c.runs + 1
      _state(self).ran_gen = _state(self).gen
      _last[1] = self
      return old_run(self, ai, entity, args)
   end
   H.stop = function(self, ai, entity, args)
      _c.stops = _c.stops + 1
      return old_stop(self, ai, entity, args)
   end
   H._start_new_effect = function(self)
      if self._hit_effect then _c.nested = _c.nested + 1 end
      local r = old_effect(self)
      local s = _state(self)
      local started_gen = s.gen
      if self._hit_effect then
         _c.effects = _c.effects + 1
         -- Same body as stock :97-103, with the generation bookkeeping in front.
         self._hit_effect:set_finished_cb(function()
            _c.completions = _c.completions + 1
            local now = _state(self)
            if now.gen == started_gen then
               _c.completion_same_gen = _c.completion_same_gen + 1
            else
               _c.completion_crossgen = _c.completion_crossgen + 1
               if now.ran_gen < now.gen then _c.completion_crossgen_prerun = _c.completion_crossgen_prerun + 1 end
               log:always('V464CENSUS crossgen completion started_gen=%d now_gen=%d ran_gen=%d ai=%s', started_gen, now.gen, now.ran_gen, tostring(self._ai ~= nil))
            end
            if not self._ai then _c.completion_no_ai = _c.completion_no_ai + 1 end
            if self._ai then
               self._ai:resume()
            end
         end)
      elseif self._no_effect_timer then
         _c.no_effect_timers = _c.no_effect_timers + 1
      end
      return r
   end
end

local function _now_us()
   local host = rawget(_G, '_host')
   if host and type(host.get_realtime_us) == 'function' then return host:get_realtime_us() end
   return radiant.get_realtime() * 1000000
end

local function _summary(tag, t)
   log:always('V464CENSUS %s t=%d thinks=%d runs=%d stops=%d effects=%d no_effect_timers=%d completions=%d same_gen=%d crossgen=%d crossgen_prerun=%d no_ai=%d nested=%d err=%d',
      tag, t, _c.thinks, _c.runs, _c.stops, _c.effects, _c.no_effect_timers, _c.completions, _c.completion_same_gen, _c.completion_crossgen, _c.completion_crossgen_prerun, _c.completion_no_ai, _c.nested, _c.err)
end

function V464.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v464_census', false) ~= true then
      log:always('PATCH v464_census SKIPPED (default off)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v464_census %s', ok and ('INSTALLED (HitStun generation census; bodies think=' .. V464.sources.think .. ' run=' .. V464.sources.run .. ' stop=' .. V464.sources.stop .. ' effect=' .. V464.sources.effect .. ')') or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   local t0 = _now_us()
   local iv
   iv = radiant.set_realtime_interval('aoc v464 census summary', 30000, function()
      _summary('SUMMARY', math.floor((_now_us() - t0) / 1000000))
   end)
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      _summary('FINAL', math.floor((_now_us() - t0) / 1000000))
      if iv then iv:destroy(); iv = nil end
   end)
end

return V464
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c23cffbe
