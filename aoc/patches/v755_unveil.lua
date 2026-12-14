--[[
   V-755 BuildingCompletionJob: one unveil start per job and owned retirement (gate v755_fix, default ON since its
   fix/control cells cells_fix_20261021_175450 / cells_control_20261021_175801; kill switch false; SP only via
   lib.mp_gate). Contract G1165.

   Defect. Job:start arms a 30 s congregate timeout (building_completion_job.lua:54-56) and every congregate task's
   completion callback (:74-80) may call _start_unveil independently. _start_unveil (:90-127) has no started/retired
   guard: each call allocates a fresh 7 s celebrate timer and a 100 ms repeating interval and overwrites
   _poof_supports_timer without releasing the previous one. A late final congregation (after the timeout) therefore
   leaves a repeating interval that is never destroyed and keeps the job alive; without celebration it re-runs
   _finish_unveil every 100 ms. _finish_unveil/destroy only own the current fields.

   Fix (stock everywhere else).
     phase    a weak job key with scalar values only: waiting -> unveiling -> retired | fault (a value that referred to
              the job, a timer or a closure would make the weak key a Lua 5.1 cycle)
     start    the original start runs under an operation depth; a synchronous last-task completion inside it is
              deferred until the original has published its 30 s timer and returned. A retired job ignores start
     unveil   one claim per job, taken before any external call; a duplicate, late or post-retirement call is a no-op.
              The body is the stock body (:90-127, pinned) in stock order -- congregate cancel, 7 s celebrate timer,
              carouse tasks, effect, ladder/scaffolding snapshot, resource teleport, 100 ms interval -- with the phase
              checked after every task/effect/support/resource/timer call; a returned timer is held locally and only
              published into an empty field, never over an active handle, else released at once
     finish   retires the job at once, then the original cleanup and its single async unveil event; a second finish is
              a no-op. destroy / restore retire first, then run the original (destroy sends no event)
     fault    an error in the unveil body or a cleanup marks the job fault, releases its owned timers and re-raises
              the original error; no unveil is fabricated and no partially mutating operation is replayed
     retry    a handle whose release throws stays owned by an explicit strong retry list served by a one-shot timer
              that is armed only while the list is non-empty
   Admission: the stock file at pinned spans and body hashes (ACE requires it unchanged; V-324 wraps Building, not the
   job). MP: MPGate.latched() first. Receipt: one bounded `V755 DELIVERED #1` the first time, outside a cell, a second
   unveil start was refused.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'
local V904 = require 'patches.v904_egress'   -- V-904: each removal pass first asks whether a builder is still up

local V755 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v755'))
local _installed = false
local _active = false
local _c = { starts = 0, unveils = 0, dup_unveil = 0, deferred = 0, deferred_run = 0, dup_finish = 0, ignored_start = 0,
             finishes = 0, retired = 0, faults = 0, released = 0, release_failed = 0, retry_ok = 0, retry_pending = 0,
             foreign = 0, delegated_mp = 0, delivered = 0 }
V755.counters = _c
V755._cell_active = false
V755.hold_celebration = true   -- V-1352; control bit mods.aoc.v1352_hold=false (cells only)

local JOB_PATH = 'stonehearth.components.building2.building_completion_job'
local FILE = 'stonehearth/components/building2/building_completion_job.lua'
local PINS = {
   start = { 31, 57, 'cc27ba0f:2048' },
   _start_run_to_root_activity = { 66, 88, 'cc6a14ff:1535' },
   _start_unveil = { 90, 127, 'adc17ef6:2235' },
   _finish_unveil = { 173, 199, '9bad3eca:966' },
   restore = { 59, 64, 'f6f1949f:326' },
   destroy = { 241, 283, 'f5e94322:1708' },
}
V755.PINS = PINS

-- stock constants of the pinned body (:9, :13)
local BUILDING = 'stonehearth:build2:building'
local CELEBRATE_TIME = 7000
local POOF_MS = 100
local RETRY_MS = 1000

local _phase = setmetatable({}, { __mode = 'k' })      -- job -> 'waiting' | 'unveiling' | 'retired' | 'fault'
local _depth = setmetatable({}, { __mode = 'k' })      -- job -> number of active original start frames
local _deferred = setmetatable({}, { __mode = 'k' })   -- job -> should_celebrate (boolean)
local _retry = {}                                      -- handle -> true (strong: a release that threw)
local _retry_n = 0
local _retry_timer = nil
V755._phase = _phase

function V755.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#FILE) == FILE and not src:find('stonehearth_ace', 1, true) and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V755.body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
end

local function _serve_retry()
   _retry_timer = nil
   for h in pairs(_retry) do
      local ok = pcall(function() h:destroy() end)
      if ok then _retry[h] = nil; _retry_n = _retry_n - 1; _c.retry_ok = _c.retry_ok + 1 end
   end
   _c.retry_pending = _retry_n
   if _retry_n > 0 then
      _retry_timer = radiant.set_realtime_timer('v755 timer release retry', RETRY_MS, _serve_retry)
   end
end

-- releases a handle; a release that throws keeps it in the retry list
local function _release(h)
   if h == nil then return true end
   local ok = pcall(function() h:destroy() end)
   if ok then _c.released = _c.released + 1; return true end
   _c.release_failed = _c.release_failed + 1
   if not _retry[h] then
      _retry[h] = true
      _retry_n = _retry_n + 1
      _c.retry_pending = _retry_n
   end
   if not _retry_timer then
      _retry_timer = radiant.set_realtime_timer('v755 timer release retry', RETRY_MS, _serve_retry)
   end
   return false
end
V755._release = _release

-- the job's own timer fields: a field is cleared only after its handle was released (else the handle moves to the
-- retry owner and the field is cleared, so nothing new can be written over it unseen)
local function _drain(self)
   for _, field in ipairs({ '_congregate_timeout', '_celebrate_timeout', '_poof_supports_timer' }) do
      local h = rawget(self, field)
      if h ~= nil then
         _release(h)
         self[field] = nil
      end
   end
end

local function _alive(self) return _phase[self] == 'unveiling' end

-- a freshly returned handle goes into an empty field of a still unveiling job, or is released at once
local function _own(self, field, h)
   if h == nil then return end
   if not _alive(self) or rawget(self, field) ~= nil then
      _release(h)
      return
   end
   self[field] = h
end

local function _receipt()
   if V755._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function()
      log:always('V755 DELIVERED #1 a building completion that had already started its unveil refused a second start (no extra 100 ms support timer)')
   end)
end

-- stock _start_unveil (:90-127) in stock order; the phase is checked after every external call
local function _unveil_body(self, should_celebrate)
   if self._congregate_timeout then
      self._congregate_timeout:destroy()
      self._congregate_timeout = nil
   end

   if should_celebrate then
      local t = radiant.set_realtime_timer('building celebrate timer', CELEBRATE_TIME, function()
            -- V-1352 (rule 9, under v904_fix): a builder still up keeps the supports past the celebration; the support
            -- interval below finishes the unveil once V-904 lets its passes run (way down clear, or its cap)
            if V755.hold_celebration and V904.hold(self) then
               self._aoc_v1352_due = true
               return
            end
            self:_finish_unveil()
         end)
      _own(self, '_celebrate_timeout', t)
      if not _alive(self) then return end

      for _, citizen in pairs(self._affected_citizens) do
         local task_group = citizen:get('stonehearth:ai'):get_task_group('stonehearth:task_groups:solo:building_celebration')
         task_group:create_task('stonehearth:celebrate:carouse', { location = self._root_point })
            :times(3)
            :start()
         if not _alive(self) then return end
      end
   end

   if should_celebrate then
      radiant.effects.run_effect(self._building_entity, 'stonehearth:effects:building_celebration_effect')
      if not _alive(self) then return end
   end

   self._all_ladders = self._building_entity:get(BUILDING):get_all_support_ladders()
   self._all_scaffolding = self._building_entity:get(BUILDING):get_all_support_scaffolding()
   if not _alive(self) then return end

   self:_collect_and_teleport_resources()
   if not _alive(self) then return end

   local h = radiant.set_realtime_interval('poof supports timer', POOF_MS, function()
         if V904.hold(self) then return end
         self:_poof_next_supports()

         if not should_celebrate or self._aoc_v1352_due then
            if radiant.empty(self._all_ladders) and radiant.empty(self._all_scaffolding) then
               self:_finish_unveil()
            end
         end
      end)
   _own(self, '_poof_supports_timer', h)
end

local function _fault(self, err)
   _phase[self] = 'fault'
   _c.faults = _c.faults + 1
   _drain(self)
   error(err, 0)
end

-- the five replacement slots, built over the given originals
function V755._make(J)
   local o_start, o_unveil, o_finish = rawget(J, 'start'), rawget(J, '_start_unveil'), rawget(J, '_finish_unveil')
   local o_restore, o_destroy = rawget(J, 'restore'), rawget(J, 'destroy')
   local W = {}

   W.start = function(self, ...)
      if not _active or MPGate.latched() then
         if MPGate.latched() then _c.delegated_mp = _c.delegated_mp + 1 end
         return o_start(self, ...)
      end
      local ph = _phase[self]
      if ph == 'retired' or ph == 'fault' then _c.ignored_start = _c.ignored_start + 1; return end
      _c.starts = _c.starts + 1
      _phase[self] = 'waiting'
      _depth[self] = (_depth[self] or 0) + 1
      local ok, err = pcall(o_start, self, ...)
      local d = _depth[self] - 1
      _depth[self] = d > 0 and d or nil
      if not ok then _fault(self, err) end
      if _depth[self] == nil then
         local celebrate = _deferred[self]
         if celebrate ~= nil then
            _deferred[self] = nil
            if _phase[self] == 'waiting' then
               _c.deferred_run = _c.deferred_run + 1
               self:_start_unveil(celebrate)
            end
         end
      end
   end

   W._start_unveil = function(self, should_celebrate)
      if not _active or MPGate.latched() then return o_unveil(self, should_celebrate) end
      local ph = _phase[self]
      if ph == nil then
         -- started before this module was active (or under MP): not owned, stock
         _c.foreign = _c.foreign + 1
         return o_unveil(self, should_celebrate)
      end
      if _depth[self] then
         _deferred[self] = should_celebrate and true or false
         _c.deferred = _c.deferred + 1
         return
      end
      if ph ~= 'waiting' then
         _c.dup_unveil = _c.dup_unveil + 1
         _receipt()
         return
      end
      _phase[self] = 'unveiling'
      _c.unveils = _c.unveils + 1
      local ok, err = pcall(_unveil_body, self, should_celebrate)
      if not ok then _fault(self, err) end
   end

   W._finish_unveil = function(self, ...)
      if not _active or MPGate.latched() then return o_finish(self, ...) end
      local ph = _phase[self]
      if ph == nil then _c.foreign = _c.foreign + 1; return o_finish(self, ...) end
      if ph == 'retired' or ph == 'fault' then _c.dup_finish = _c.dup_finish + 1; return end
      _phase[self] = 'retired'
      _c.finishes = _c.finishes + 1
      local ok, err = pcall(o_finish, self, ...)
      if not ok then _fault(self, err) end
   end

   W.restore = function(self, ...)
      if _active and not MPGate.latched() then
         _phase[self] = 'retired'
         _c.retired = _c.retired + 1
      end
      return o_restore(self, ...)
   end

   W.destroy = function(self, ...)
      if not _active or MPGate.latched() then return o_destroy(self, ...) end
      if _phase[self] ~= 'fault' then _phase[self] = 'retired' end
      _c.retired = _c.retired + 1
      local ok, err = pcall(o_destroy, self, ...)
      if not ok then _fault(self, err) end
   end
   return W
end

local function _install(t)
   local J
   t:preflight(function()
      J = radiant.mods.require(JOB_PATH)
      assert(type(J) == 'table', 'BuildingCompletionJob missing')
      assert(rawget(J, '_aoc_v755') == nil, 'already patched')
      for name in pairs(PINS) do _pin(rawget(J, name), name) end
      assert(type(rawget(J, '_poof_next_supports')) == 'function' and type(rawget(J, '_collect_and_teleport_resources')) == 'function', 'BuildingCompletionJob shape')
   end)
   local W = V755._make(J)
   for _, name in ipairs({ 'start', '_start_unveil', '_finish_unveil', 'restore', 'destroy' }) do t:mut(J, name, W[name]) end
   t:sentinel(J, '_aoc_v755', true)
   t:fault('after_wraps')
end

function V755.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v755_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v755_fix', true) == false then
      log:always('PATCH v755_fix SKIPPED (kill switch mods.aoc.v755_fix=false)')
      return
   end
   if radiant.util.get_config('v1352_hold', true) == false then V755.hold_celebration = false end
   local ok, err = TXN.run('v755_fix', _install)
   if ok then _active = true end
   log:always('PATCH v755_fix %s', ok and 'INSTALLED (one unveil start per building completion; owned retirement of its timers; MP delegates to stock)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v755', _c) end)
   end
end

V755._set_active = function(on) _active = on == true end

return V755
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7a858238
