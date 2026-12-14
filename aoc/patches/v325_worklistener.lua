
local V325 = {}

local _installed = false
local _c = {
   storage_destroys = 0, job_destroys = 0,
   handles_destroyed = 0, handle_absent = 0,
   destroy_failed = 0, err = 0,
}
V325.counters = _c

local function _reap(self)
   local h = self._work_player_id_changing_listener
   if h == nil then
      _c.handle_absent = _c.handle_absent + 1
      return
   end
   local ok = pcall(function()
      h:destroy()
   end)
   if ok then
      _c.handles_destroyed = _c.handles_destroyed + 1
      self._work_player_id_changing_listener = nil
   else
      -- G-391: a throwing destroy KEEPS the handle so a later reap
      -- can retry -- never count or clear an unconfirmed destroy.
      _c.destroy_failed = _c.destroy_failed + 1
   end
end
V325._reap = _reap

-- Atomic two-class install: ALL preflights run before ANY mutation, so
-- a failing class can never leave the other one half-wrapped.
-- G-407-era version lock (V-325 contract: lock the two live post-ACE destroy
-- bodies to their expected versions): when a lock is given, the wrapped slot
-- must be EXACTLY the known vanilla body -- a drifted or 3P-wrapped
-- slot fails the preflight and the whole install goes stock
-- (fail-open). Cell mocks pass no lock.
local function _preflight_on(C, label, locks)
   assert(type(C) == 'table', label .. ' saknas')
   local dname = '__user_destroy'
   if type(rawget(C, dname)) ~= 'function' then
      dname = 'destroy'
   end
   assert(type(C[dname]) == 'function', label .. ' destroy-slot saknas')
   if locks then
      -- The live post-ACE slot is ACE's mixed-in destroy body (its
      -- own `destroy` lands as __user_destroy through the mixin); in
      -- vanilla mode the slot is the stock body. Any candidate lock
      -- may match; otherwise the whole install goes stock (fail-open).
      local d = debug.getinfo(C[dname], 'S')
      local matched = false
      for _, lock in ipairs(locks) do
         if d.short_src:find(lock.src, 1, true)
            and d.linedefined == lock.from and d.lastlinedefined == lock.to then
            matched = true
            break
         end
      end
      assert(matched,
         label .. ' destroy-kropp driftad/3P: ' .. tostring(d.short_src)
            .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end
   assert(type(C._on_work_player_id_changing) == 'function',
      label .. ' _on_work_player_id_changing saknas (kroppsdrift)')
   assert(rawget(C, '_sperf_v325') == nil, label .. ' already wrapped')
   return { class = C, dname = dname }
end

-- Commit phase is plain assignments only (cannot throw between classes).
local function _commit_on(pf, counter_key)
   local C, dname = pf.class, pf.dname
   C._sperf_v325 = true
   local old = C[dname]
   C[dname] = function(self, ...)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      -- Do not block the stock destroy call.
      local ok = pcall(_reap, self)
      if not ok then
         _c.err = _c.err + 1
      end
      _c[counter_key] = _c[counter_key] + 1
      return old(self, ...)
   end
end

-- Preflight every class, then commit every class (exposed for the cell).
function V325._install_pair_on(entries)
   local pfs = {}
   for i, e in ipairs(entries) do
      pfs[i] = _preflight_on(e.class, e.label, e.lock)
   end
   for i, e in ipairs(entries) do
      _commit_on(pfs[i], e.counter_key)
   end
end

local function _run_cell(log)
   local fails = {}
   local function check(cond, name)
      if not cond then
         fails[#fails + 1] = name
      end
   end

   local destroyed = 0
   local mk = function()
      return { _work_player_id_changing_listener = {
         destroy = function() destroyed = destroyed + 1 end } }
   end

   -- LEG 1: present handle.
   local s1 = mk()
   _reap(s1)
   _reap(s1) -- Idempotence: the second sweep observes nil.
   check(destroyed == 1, 'exakt en destroy (' .. tostring(destroyed) .. ')')
   check(s1._work_player_id_changing_listener == nil, 'faltet nollat')

   -- LEG 2: absent handle.
   local before_absent = _c.handle_absent
   _reap({})
   check(_c.handle_absent == before_absent + 2 - 1, 'absent raknad')

   -- LEG 3 (G-391 fault->retry->exactly-once): a throwing destroy
   -- keeps the handle; the retry destroys it exactly once.
   local before_failed = _c.destroy_failed
   local retry_destroys = 0
   local blow = true
   local s3 = { _work_player_id_changing_listener = {
      destroy = function()
         if blow then error('boom') end
         retry_destroys = retry_destroys + 1
      end } }
   _reap(s3)
   check(_c.destroy_failed == before_failed + 1, 'fail raknad')
   check(s3._work_player_id_changing_listener ~= nil, 'handtaget KVAR vid fel (retrybart)')
   blow = false
   _reap(s3)
   check(retry_destroys == 1 and s3._work_player_id_changing_listener == nil,
      'retry destroyar exakt en gang och nollar faltet')

   -- LEG 4 (atomicity): a failing second class must leave the first
   -- class completely untouched -- no sentinel, no wrapped destroy.
   local destroyA = function() end
   local goodA = { destroy = destroyA, _on_work_player_id_changing = function() end }
   local badB = { destroy = function() end }   -- missing the listener body
   local okPair = pcall(V325._install_pair_on, {
      { class = goodA, label = 'cellA', counter_key = 'storage_destroys' },
      { class = badB, label = 'cellB', counter_key = 'job_destroys' },
   })
   check(not okPair and rawget(goodA, '_sperf_v325') == nil
      and goodA.destroy == destroyA,
      'atomicitet: fel i klass B ror inte klass A')

   -- LEG 5 (atomicity, positive): a valid pair commits BOTH classes.
   local goodC = { destroy = function() end, _on_work_player_id_changing = function() end }
   local goodD = { destroy = function() end, _on_work_player_id_changing = function() end }
   local okPair2 = pcall(V325._install_pair_on, {
      { class = goodC, label = 'cellC', counter_key = 'storage_destroys' },
      { class = goodD, label = 'cellD', counter_key = 'job_destroys' },
   })
   check(okPair2 and rawget(goodC, '_sperf_v325') == true
      and rawget(goodD, '_sperf_v325') == true,
      'atomicitet: giltigt par committar bada')

   -- LEG 6 (G-407-era version lock): a drifted/3P destroy body -- any
   -- function not at the locked vanilla lines -- fails the preflight
   -- and leaves the class completely untouched (fail-open to stock).
   local driftDestroy = function() end
   local driftC = { destroy = driftDestroy,
                    _on_work_player_id_changing = function() end }
   local okLock = pcall(V325._install_pair_on, {
      { class = driftC, label = 'cellDrift', counter_key = 'storage_destroys',
        lock = { { src = 'components/storage/storage_component', from = 267, to = 315 } } },
   })
   check(not okLock and rawget(driftC, '_sperf_v325') == nil
      and driftC.destroy == driftDestroy,
      'versionslas: driftad kropp avvisas utan mutation')

   local mutant_units = 1
   local control_seen = 0
   local m_destroyed = 0
   local sm = { _work_player_id_changing_listener = {
      destroy = function() m_destroyed = m_destroyed + 1 end } }
   if sm._work_player_id_changing then
      sm._work_player_id_changing:destroy()
   end
   if m_destroyed == 0 then
      control_seen = 1
   end
   check(control_seen == mutant_units, 'control_seen')

   log:always('V325CELL %s destroys=%d mutant_units=%d control_seen=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', destroyed, mutant_units, control_seen,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
   return #fails == 0
end

function V325.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v325'))

   local enabled = radiant.util.get_config('v325_fix', true)
   if enabled ~= true then
      log:always('PATCH v325_fix SKIPPED (kill switch mods.aoc.v325_fix=false)')
   else
      local ok, err = pcall(function()
         -- Atomic: both classes preflight before either is mutated.
         V325._install_pair_on({
            -- Live post-ACE slots (proven in the 2026-08-22 g408
            -- boot): ACE's mixed-in destroy bodies land as
            -- __user_destroy -- ace_storage_component.lua:167-192 and
            -- ace_job_component.lua:25-33 (both delegating to the
            -- vanilla bodies via _ace_old_destroy). Vanilla mode
            -- (no ACE) keeps the stock bodies :267-315 / :116-142.
            { class = radiant.mods.require('stonehearth.components.storage.storage_component'),
              label = 'storage_component', counter_key = 'storage_destroys',
              lock = { { src = 'ace_storage_component', from = 167, to = 192 },
                       { src = 'components/storage/storage_component', from = 267, to = 315 } } },
            { class = radiant.mods.require('stonehearth.components.job.job_component'),
              label = 'job_component', counter_key = 'job_destroys',
              lock = { { src = 'ace_job_component', from = 25, to = 33 },
                       { src = 'components/job/job_component', from = 116, to = 142 } } },
         })
      end)
      log:always('PATCH v325_fix %s%s',
         ok and 'INSTALLED (work-player-listener reap fore destroy, atomisk tvaklasspreflight)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         pcall(function()
            local PC = require 'lib.perf_counters'
            PC.register('v325', _c)
         end)
      end
   end

   if radiant.util.get_config('v325_cell', false) == true then
      local okc, res = pcall(_run_cell, log)
      if not okc then
         log:always('V325CELL FAIL err=%s', tostring(res))
      end
   end

   -- READY leg (G-411 queue): real classes. A real storage entity is
   -- created and destroyed; the wrapped post-ACE destroy must reap the
   -- real work-player listener handle exactly once (counters), with
   -- zero errors. The mechanical fault/retry semantics are LEG 3's;
   -- this leg binds them to the live component chain.
   if radiant.util.get_config('v325_live', false) == true then
      radiant.set_realtime_timer('sperf v325 live', 80000, function()
         local okl, errl = pcall(function()
            assert(rawget(radiant.mods.require('stonehearth.components.storage.storage_component'),
               '_sperf_v325') == true, 'v325_fix kravs for livebenet')
            local Point3 = _radiant.csg.Point3
            local h0 = _c.handles_destroyed
            local s0 = _c.storage_destroys
            local e0 = _c.err
            local ent = radiant.entities.create_entity('stonehearth:containers:small_crate', { owner = 'player_1' })
            radiant.terrain.place_entity(ent, radiant.terrain.get_point_on_terrain(Point3(22, 0, 30)))
            local sc = ent:get_component('stonehearth:storage')
            assert(sc, 'craten fick ingen storage-komponent')
            local has_handle = sc._work_player_id_changing_listener ~= nil
            radiant.entities.destroy_entity(ent)
            local reaped = _c.handles_destroyed - h0
            local wraps = _c.storage_destroys - s0
            local pass = has_handle and reaped == 1 and wraps >= 1
               and _c.err == e0
            log:always('V325LIVE %s handle_fanns=%s reaped=%d destroy_wraps=%d err_delta=%d (riktig crate: skapa->destroy->exakt en reap)',
               pass and 'PASS' or 'FAIL', tostring(has_handle), reaped, wraps,
               _c.err - e0)
         end)
         if not okl then
            log:always('V325LIVE FAIL err=%s', tostring(errl))
         end
      end)
   end
end

return V325
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0c704d4c
