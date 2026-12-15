--[[
   V-486 A miner finishes its sweep before a building takes it to carry stone (player toggle miners_finish_sweep,
   default OFF: ACE's behaviour; read live, the host's setting; kill switch mods.aoc.v486_fix=false removes the
   wrappers; server, ACE only, MPGate first).

   ACE's build task group (stonehearth:work, 0.36-0.56) holds stonehearth_ace:collect_building_material; its action
   (stonehearth_ace/ai/actions/fabrication/collect_building_material.lua, start_thinking :22-54) is ready as soon as a
   building being built still needs the material, at utility 1 when 50 or fewer are banked (MIN_BANKED/MAX_BANKED,
   :18-20). A starving building therefore takes every miner to the building each time a hunk of stone falls (about 3 %
   of blocks in ACE's loot table), so five workers walk to the mine, one cuts five stones, and all of them carry the
   stones back (Alviun, CR-714: "en verklig dålig hearthlings moment").

   The rule (Alviun's choice, CR-778): while a worker is in a mining sweep -- it mined a block within SWEEP_GAP_S game
   seconds and its mining zone still has blocks left -- the collect action does not become ready for it; it starts
   thinking when the sweep ends, and at the latest SWEEP_MAX_S after that sweep began (a deadline fixed per waiting
   action: a new sweep never moves it), so a building never starves. A waiting action looks again at least every
   RECHECK_S, so switching the toggle off releases it within a game minute. Other work, needs, combat, a zone
   switched off and every other worker are the game's.

   Units: CalendarService:get_elapsed_time and a numeric set_timer count GAME SECONDS (calendar_service.lua:204-207,
   270-276; ticks_per_second 9). Until the G-1471 review (2026-12-15) the constants were milliseconds, so the toggle
   held a miner for days.

   Seam: a pass-through wrapper on the live DigAdjacent._mine_block (ACE's, ace_dig_adjacent_action.lua:31-83) records
   each mined block per worker; a wrapper on ACE's CollectBuildingMaterial start_thinking/stop_thinking/destroy defers
   the body behind a game timer while the worker is in a sweep. No body is replaced.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v486'))
local _installed = false
local _c = { mined = 0, sweeps = 0, deferred = 0, released = 0, finished_sweep = 0, at_deadline = 0, toggled_off = 0,
             rechecks = 0, replaced = 0, capped = 0, passed = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.SWEEP_GAP_S = 5 * 60      -- five game minutes since the last mined block
V.SWEEP_MAX_S = 30 * 60     -- thirty game minutes from the sweep's start at most
V.RECHECK_S = 60            -- a waiting action looks again at least this often
local MIN_S = 1

local _sweep = {}   -- entity id -> { start, last, zone }
V._sweep = _sweep

local function now() return stonehearth.calendar:get_elapsed_time() end

-- the toggle; read live, so the host's setting applies at once
V.on = function() return radiant.util.get_global_config('mods.aoc.miners_finish_sweep', false) == true end
local _on_override = nil   -- tests
function V._set_on(v) _on_override = v end
local function _on()
   if _on_override ~= nil then return _on_override end
   return V.on()
end

local function zone_has_blocks(zone)
   if not (zone and zone:is_valid()) then return false end
   local mz = zone:get_component('stonehearth:mining_zone')
   if not mz then return false end
   local ok, n = pcall(function()
      if mz.get_enabled and mz:get_enabled() == false then return 0 end
      local reg = mz:get_region()
      return reg and reg:get():get_area() or 0
   end)
   return ok and n > 0
end

-- the worker's current sweep while it still holds the collect action back, or nil (an ended sweep is forgotten)
local function live_sweep(entity)
   local id = entity:get_id()
   local s = _sweep[id]
   if not s then return nil end
   local t = now()
   if t - s.start >= V.SWEEP_MAX_S then _c.capped = _c.capped + 1; _sweep[id] = nil; return nil end
   if t - s.last >= V.SWEEP_GAP_S or not zone_has_blocks(s.zone) then _sweep[id] = nil; return nil end
   return s
end

-- game seconds the worker's sweep still holds the collect action back, or nil
function V.hold_s(entity)
   local s = live_sweep(entity)
   if not s then return nil end
   return math.max(MIN_S, math.min(s.last + V.SWEEP_GAP_S, s.start + V.SWEEP_MAX_S) - now())
end

function V.mark(entity, zone)
   local id, t = entity:get_id(), now()
   local s = _sweep[id]
   if not s or t - s.last >= V.SWEEP_GAP_S or t - s.start >= V.SWEEP_MAX_S then
      _sweep[id] = { start = t, last = t, zone = zone }
      _c.sweeps = _c.sweeps + 1
   else
      s.last, s.zone = t, zone
   end
   _c.mined = _c.mined + 1
end

function V._wrap_dig(Dig)
   local old = Dig._mine_block
   assert(type(old) == 'function', '_mine_block missing')
   assert(rawget(Dig, '_aoc_v486') == nil, 'dig already wrapped')
   rawset(Dig, '_aoc_v486', true)
   Dig._mine_block = function(self, ai, entity, mining_zone, block, ...)
      local res = old(self, ai, entity, mining_zone, block, ...)
      -- recorded with the toggle off too (a table write per mined block): the hold works from the first block after
      -- the toggle is switched on, and sweeps and blocks are counted the same way in both settings
      if res and entity and entity:is_valid() then
         local ok = pcall(V.mark, entity, mining_zone)
         if not ok then _c.faults = _c.faults + 1 end
      end
      return res
   end
end

function V._wrap_collect(A)
   assert(rawget(A, '_aoc_v486') == nil, 'collect already wrapped')
   local old_start, old_stop, old_destroy = A.start_thinking, A.stop_thinking, A.destroy
   assert(type(old_start) == 'function' and type(old_stop) == 'function' and type(old_destroy) == 'function', 'collect methods missing')
   rawset(A, '_aoc_v486', true)
   -- one wait per action instance: { deadline, timer }
   local function cancel(self)
      local w = rawget(self, '_aoc_v486_wait')
      if w then
         self._aoc_v486_wait = nil
         if w.timer then w.timer:destroy(); w.timer = nil end
         return true
      end
      return false
   end
   local look
   local function schedule(self, w, ai, entity, args, dt)
      w.timer = stonehearth.calendar:set_timer('aoc v486 sweep', dt, function()
         w.timer = nil
         if rawget(self, '_aoc_v486_wait') == w then look(self, w, ai, entity, args) end
      end)
   end
   look = function(self, w, ai, entity, args)
      _c.rechecks = _c.rechecks + 1
      local t = now()
      local why
      if not _on() then why = 'off'
      elseif t >= w.deadline then why = 'deadline'
      elseif not (entity and entity:is_valid()) then why = 'gone'
      else
         local hold = V.hold_s(entity)
         if not hold then why = 'swept'
         else return schedule(self, w, ai, entity, args, math.max(MIN_S, math.min(hold, w.deadline - t, V.RECHECK_S))) end
      end
      self._aoc_v486_wait = nil
      _c.released = _c.released + 1
      if why == 'swept' then
         _c.finished_sweep = _c.finished_sweep + 1
         if not V._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            log:always('V486 DELIVERED #1 a miner finished its sweep before a building took it to carry stone')
         end
      elseif why == 'deadline' then _c.at_deadline = _c.at_deadline + 1
      elseif why == 'off' then _c.toggled_off = _c.toggled_off + 1 end
      return old_start(self, ai, entity, args)
   end
   A.start_thinking = function(self, ai, entity, args, ...)
      -- a new start while an earlier one still waits (no stop between) drops the earlier wait and its timer
      if cancel(self) then _c.replaced = _c.replaced + 1 end
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old_start(self, ai, entity, args, ...)
      end
      if not _on() then return old_start(self, ai, entity, args, ...) end
      local s = entity and entity:is_valid() and live_sweep(entity)
      if not s then
         _c.passed = _c.passed + 1
         return old_start(self, ai, entity, args, ...)
      end
      _c.deferred = _c.deferred + 1
      local w = { deadline = s.start + V.SWEEP_MAX_S }
      self._aoc_v486_wait = w
      schedule(self, w, ai, entity, args, math.max(MIN_S, math.min(V.hold_s(entity) or MIN_S, w.deadline - now(), V.RECHECK_S)))
   end
   A.stop_thinking = function(self, ...)
      cancel(self)
      return old_stop(self, ...)
   end
   A.destroy = function(self, ...)
      cancel(self)
      return old_destroy(self, ...)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v486_fix', true) == false then
      log:always('PATCH v486_fix SKIPPED (kill switch mods.aoc.v486_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local Dig = radiant.mods.require('stonehearth.ai.actions.mining.dig_adjacent_action')
      assert(type(Dig) == 'table', 'DigAdjacent missing')
      local f = radiant.mods.require('stonehearth_ace.ai.actions.fabrication.collect_building_material')
      local A = type(f) == 'table' and rawget(f, '_base_action')
      assert(type(A) == 'table' and A.does == 'stonehearth_ace:collect_building_material', 'not ACE\'s CollectBuildingMaterial')
      V._wrap_dig(Dig)
      V._wrap_collect(A)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v486', _c) end) end
   log:always('PATCH v486_fix %s', ok and ('INSTALLED (toggle miners_finish_sweep=' .. tostring(V.on()) .. '; on: a miner finishes its sweep, at most 30 game minutes, before a building takes it to carry stone; MP keeps ACE\'s)')
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e2c6a654
