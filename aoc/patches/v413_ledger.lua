--[[
   V-413 lifecycle ledger (gate v413_ledger, default OFF). Read-only
   pass-through wrappers that turn the remaining lifecycle legs into
   measured counters instead of assumptions:

     started   every _on_started_looking, and whether a live timer
               exists afterwards (stock early-returns if one already
               does, so timer-after-started must hold either way);
     relook    a started on an instance whose previous stop went
               through the (replica or stock) stop path -- the
               meal-found -> look-again cycle;
     reset     _reset_timer calls; with v413_fix ON these come only
               from the search found-callbacks, so they count
               meals found via the 45-60 s search;
     wakeup    the search path fires and arms BOTH item finders;
     destroy   USER destroy-body entry/exit, split by mid-looking
               (live timer at entry) and verified field-clean after
               the full chain.

   G-582 ownership law: the destroy leg wraps the RAW __user_destroy
   slot and writes back with rawset. Assigning to the `destroy` key
   is forbidden -- ACE unclasslib's class_mt.__newindex renames that
   assignment into __user_destroy, which OVERWRITES the V-145->stock
   chain; the generated destroy then early-returns on its own
   __destroyed flag and the stock body never runs (the earlier
   "surviving listeners" reading was exactly this harness artifact
   and is retracted). __destroyed is recorded at user-body entry so
   a pre-flagged entry is visible instead of silent.

   Known owners at wrap time (this module must install after V413Fix
   and V570): _on_stopped_looking is stock (:77-81) or the v413_fix
   replica in v413_foodtimer.lua; __user_destroy is v145's wrapper
   (v570_wins.lua) or the stock user body; _wakeup is ACE's monkey
   patch. Anything else is foreign and the whole module SKIPs
   loudly. Every wrapper forwards verbatim and never pcalls, so
   error semantics are untouched; after-checks simply do not run on
   a throw.
]]

local V413Ledger = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v413ledger'))
local _installed = false

local _c = {
   started = 0, timer_ok = 0, relook = 0,
   stops = 0, resets = 0,
   wakeups = 0, search_armed = 0,
   destroys = 0, mid_looking = 0, destroy_clean = 0,
   destroy_pre_flagged = 0,
}
V413Ledger.counters = _c

-- Accepted owners per method: { {src_fragment, first_line, last_line}, ... }.
-- A nil line pair accepts any span from that source file (used for AOC's
-- own bodies, whose spans move with unrelated edits in the same file).
local _OWNERS = {
   _on_started_looking = {
      { 'stonehearth/ai/observers/food_available_observer', 67, 75 },
   },
   _on_stopped_looking = {
      { 'stonehearth/ai/observers/food_available_observer', 77, 81 },
      { 'v413_foodtimer', nil, nil },
   },
   _reset_timer = {
      { 'stonehearth/ai/observers/food_available_observer', 83, 100 },
   },
   _wakeup = {
      { 'ace_food_available_observer', 52, 102 },
      { 'stonehearth/ai/observers/food_available_observer', 116, 168 },
   },
   __user_destroy = {
      { 'v570_wins', nil, nil },
      { 'stonehearth/ai/observers/food_available_observer', 170, 185 },
   },
}

local function _assert_owner(name, fn)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.short_src):gsub('\\', '/')
   for _, o in ipairs(_OWNERS[name]) do
      if src:find(o[1], 1, true)
            and (o[2] == nil or (d.linedefined == o[2] and d.lastlinedefined == o[3])) then
         return
      end
   end
   error(string.format('%s foreign: %s:%d-%d', name, src,
      d.linedefined or -1, d.lastlinedefined or -1))
end

local function _install()
   local FAO = radiant.mods.require('stonehearth.ai.observers.food_available_observer')
   assert(type(FAO) == 'table', 'FoodAvailableObserver missing')
   assert(rawget(FAO, '_sperf_v413_ledger') == nil, 'already wrapped')

   for _, name in ipairs({ '_on_started_looking', '_on_stopped_looking',
                           '_reset_timer', '_wakeup' }) do
      _assert_owner(name, FAO[name])
   end
   -- G-582: the destroy leg owns the RAW __user_destroy slot; the
   -- `destroy` key itself is never read as a wrap target and never
   -- assigned (class_mt.__newindex would rename the assignment and
   -- clobber the V-145->stock chain).
   local old_udestroy = rawget(FAO, '__user_destroy')
   _assert_owner('__user_destroy', old_udestroy)

   local old_started = FAO._on_started_looking
   FAO._on_started_looking = function(self, ...)
      _c.started = _c.started + 1
      if self._aoc_v413L_stopped then
         self._aoc_v413L_stopped = nil
         _c.relook = _c.relook + 1
      end
      local r = old_started(self, ...)
      if self._looking_timeout ~= nil then
         _c.timer_ok = _c.timer_ok + 1
      end
      return r
   end

   local old_stopped = FAO._on_stopped_looking
   FAO._on_stopped_looking = function(self, ...)
      _c.stops = _c.stops + 1
      self._aoc_v413L_stopped = true
      return old_stopped(self, ...)
   end

   local old_reset = FAO._reset_timer
   FAO._reset_timer = function(self, ...)
      _c.resets = _c.resets + 1
      return old_reset(self, ...)
   end

   local old_wakeup = FAO._wakeup
   FAO._wakeup = function(self, ...)
      _c.wakeups = _c.wakeups + 1
      local r = old_wakeup(self, ...)
      if self._ground_if ~= nil and self._storage_if ~= nil then
         _c.search_armed = _c.search_armed + 1
      end
      return r
   end

   local udestroy_wrap = function(self, ...)
      _c.destroys = _c.destroys + 1
      -- The generated destroy sets __destroyed BEFORE calling the
      -- user body, so true here is the normal single-entry state;
      -- the counter exists to make a double-entry or foreign-entry
      -- pattern visible rather than to alarm on the normal case.
      if rawget(self, '__destroyed') == true then
         _c.destroy_pre_flagged = _c.destroy_pre_flagged + 1
      end
      local mid = self._looking_timeout ~= nil
      if mid then
         _c.mid_looking = _c.mid_looking + 1
      end
      local r = old_udestroy(self, ...)
      local dirty = {}
      for _, f in ipairs({ '_looking_timeout', '_ground_if', '_storage_if',
                           '_looking_listener', '_stopped_looking_listener' }) do
         if self[f] ~= nil then dirty[#dirty + 1] = f end
      end
      if #dirty == 0 then
         _c.destroy_clean = _c.destroy_clean + 1
      elseif _c.destroys <= 5 then
         -- R9a red flag (clean_delta=0): name the surviving field
         -- instead of leaving an uninterpretable zero.
         log:always('V413LEDGER DIRTY-DESTROY #%d falt=%s',
            _c.destroys, table.concat(dirty, ','))
      end
      if mid and _c.mid_looking <= 3 then
         log:always('V413LEDGER mid-looking destroy #%d clean=%d',
            _c.mid_looking, _c.destroy_clean)
      end
      return r
   end
   rawset(FAO, '__user_destroy', udestroy_wrap)

   FAO._sperf_v413_ledger = true
end

local function _row(tag)
   log:always('V413LEDGER %s started=%d timer_ok=%d relook=%d stops=%d resets=%d wakeups=%d search_armed=%d destroys=%d mid_looking=%d destroy_clean=%d destroy_pre_flagged=%d',
      tag, _c.started, _c.timer_ok, _c.relook, _c.stops, _c.resets,
      _c.wakeups, _c.search_armed, _c.destroys, _c.mid_looking,
      _c.destroy_clean, _c.destroy_pre_flagged)
end

function V413Ledger.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v413_ledger', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v413_ledger SKIPPED err=' .. tostring(err))
      return
   end
   log:always('PATCH v413_ledger INSTALLED (lifecycle pass-through counters; stock semantics untouched)')
   _row('BASELINE')
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      _row('FINAL')
   end)

   -- Targeted destroy leg (gate v413_destroy_probe, default OFF;
   -- DISPOSABLE WORLDS ONLY). Three natural windows in three worlds
   -- produced destroys=0 -- nothing ever tore an observer down inside
   -- a short bench window. The probe destroys ONE citizen entity a
   -- moment after completion (outside the dispatch), so the observer's
   -- real teardown chain runs through the wrappers above and the
   -- mid-looking/clean counters finally carry a measured value.
   if radiant.util.get_config('v413_destroy_probe', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         radiant.set_realtime_timer('aoc v413 destroy probe', 500, function()
            local ok, err = pcall(function()
               local pop = stonehearth.population:get_population('player_1')
               assert(pop, 'player_1 population saknas')
               local victim = nil
               for _, cit in pop:get_citizens():each() do
                  if cit and cit:is_valid() then victim = cit; break end
               end
               assert(victim, 'ingen citizen att riva')
               local d0, m0, c0 = _c.destroys, _c.mid_looking, _c.destroy_clean
               radiant.entities.destroy_entity(victim)
               log:always('V413LEDGER DESTROYPROBE destroys_delta=%d mid_looking_delta=%d clean_delta=%d',
                  _c.destroys - d0, _c.mid_looking - m0, _c.destroy_clean - c0)
               _row('FINAL')
            end)
            if not ok then
               log:always('V413LEDGER DESTROYPROBE FAIL err=%s', tostring(err))
            end
         end)
      end)
   end
end

return V413Ledger
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fd38438a
