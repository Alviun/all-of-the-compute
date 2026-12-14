--[[
   V-539 read-only census (gate v539_census, DEFAULT OFF; no product change, no receipt).

   ACE AuraBuff:_on_pulse (stonehearth_ace/monkey_patches/ace_aura_buff.lua:10-87) calls
   radiant.entities.get_player_id(target) (:39; radiant/modules/entities.lua:313-315 -> native entity:get_player_id)
   for every sensor occupant that passes the self filter (:38), BEFORE the target_any_player short-circuit (:40). With
   target_any_player true and emit_if_enemies_nearby nil/false the value is never read (:41-42 and :59 are skipped).
   The six shipped producers (warmth_source 20m, beehive / bee_skep 5m, everlasting_summer / devotion 25m,
   tended_planter 30m) all set radius and target_type 'mob'.

   Measured without touching any class or global slot:
     - natural volume: per-INSTANCE observers on the live aura script controllers found through
       _radiant.sim.get_all_entities -> stonehearth:buffs -> buff._script_controller (script
       'stonehearth:buff_scripts:aura', live class = the pinned ACE body). The observer replaces the instance's
       _on_pulse slot (V-094's per-instance adapter when present, else the class body) with a pass-through that first
       counts, read-only, what the pinned body will do (:15-25 early returns, :32-38 occupants and self filter) and
       then times the inclusive pulse. Errors are rethrown unchanged. Removable getter calls = eligible occupants of
       pulses whose tuning has target_any_player and no emit_if_enemies_nearby.
     - per-second burst of removable calls (real-time buckets) and pulses.
     - bench: the stock scan (:32-66 statements, sensor read through get_component so nothing is created) against the
       narrow gated scan on the same live controllers in interleaved ABBA blocks, with a parity pass first, plus the
       per-pulse dispatch a fix wrapper would add (MPGate.latched + one call layer).
   Auto mode (gate on): every v539_census_period_s (default 60) real seconds a rescan instruments new controllers and
   one V539CENSUS SUMMARY row is written; FINAL at benchmark completion. Install refuses (nothing instrumented) unless
   the aura class _on_pulse / _is_within_range and the two radiant.entities getters are the pinned bodies.
]]

local MPGate = require 'lib.mp_gate'

local V539 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v539'))
local _installed = false
local _live = false
local _c = { scans = 0, seen = 0, instrumented = 0, v094_adapted = 0, foreign = 0, conflicts = 0, uninstrumented = 0,
             pulses_any = 0, pulses_other = 0, early = 0, no_sensor = 0, occupants = 0, eligible_any = 0,
             eligible_other = 0, removable = 0, wall_us_any = 0, wall_us_other = 0, wall_us_max = 0,
             fixture_pulses = 0, fixture_removable = 0, pulse_err = 0, count_err = 0, err = 0 }
V539.counters = _c
V539._reg = setmetatable({}, { __mode = 'k' })
local _burst = { sec = -1, n = 0, pulses = 0, max = 0, max_pulses = 0 }
V539._burst = _burst

local AURA_SCRIPT = 'stonehearth:buff_scripts:aura'
local PINS = {
   on_pulse = { 'monkey_patches/ace_aura_buff.lua', 10, 87, '04d09909:3481' },
   is_within_range = { 'data/buffs/scripts/aura_buff.lua', 74, 82, 'be0a4739:393' },
   get_player_id = { 'modules/entities.lua', 313, 315, 'ea03536c:114' },
   get_target_type = { 'modules/entities.lua', 339, 342, '0e6993a5:263' },
}
V539.PINS = PINS

function V539.body_hash(fn)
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
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V539.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V539._matches = _matches

local function _us()
   local h = rawget(_G, '_host')
   return (h and h.get_realtime_us) and h:get_realtime_us() or 0
end
V539._us = _us

local function _class()
   local cls = radiant.mods.load_script(AURA_SCRIPT)
   assert(type(cls) == 'table', 'aura script class missing')
   return cls
end

-- The pinned bodies the counting, the stock scan copy and the bench rely on; asserts with the reason.
function V539.admit()
   local cls = _class()
   for _, ch in ipairs({
      { rawget(cls, '_on_pulse'), PINS.on_pulse, 'AuraBuff._on_pulse (ACE)' },
      { cls._is_within_range, PINS.is_within_range, 'AuraBuff._is_within_range' },
      { radiant.entities.get_player_id, PINS.get_player_id, 'radiant.entities.get_player_id' },
      { radiant.entities.get_target_type, PINS.get_target_type, 'radiant.entities.get_target_type' },
   }) do
      local ok, why = _matches(ch[1], ch[2])
      assert(ok, ch[3] .. ' is not the pinned body: ' .. tostring(why))
   end
   return cls
end

-- Read-only count of what the pinned body (:11-38) will iterate: early return, occupants, self-filtered occupants.
local function _count(self)
   local tuning = self._tuning
   local ent = self._entity
   if type(tuning) ~= 'table' or ent == nil then return 0, 0, 'no_tuning' end
   if not tuning.ignore_sleep then
      if radiant.entities.has_buff(ent, 'stonehearth:buffs:sleeping') or radiant.entities.has_buff(ent, 'stonehearth:buffs:recuperating') then
         return 0, 0, 'early'
      end
   end
   if not tuning.ignore_incapacitation then
      if radiant.entities.has_buff(ent, 'stonehearth:buffs:incapacitated') then
         return 0, 0, 'early'
      end
   end
   local sl = ent:get_component('sensor_list')
   local sensor = sl and sl:get_sensor(tuning.sensor_name or 'sight')
   if not sensor then return 0, 0, 'no_sensor' end
   local self_id = ent:get_id()
   local occ, elig = 0, 0
   for id in sensor:each_contents() do
      occ = occ + 1
      if id ~= self_id or tuning.affect_self then elig = elig + 1 end
   end
   return occ, elig, nil
end
V539._count = _count

local function _removable_tuning(t)
   return type(t) == 'table' and t.target_any_player and not t.emit_if_enemies_nearby and true or false
end
V539._removable_tuning = _removable_tuning

local function _book(st, okC, occ, elig, why, dt)
   if not okC then
      _c.count_err = _c.count_err + 1
      return
   end
   local any = _removable_tuning(st.sc._tuning)
   if why == 'early' then _c.early = _c.early + 1 elseif why == 'no_sensor' then _c.no_sensor = _c.no_sensor + 1 end
   _c.occupants = _c.occupants + occ
   if dt > _c.wall_us_max then _c.wall_us_max = dt end
   st.pulses = st.pulses + 1
   if any then
      _c.pulses_any = _c.pulses_any + 1
      _c.eligible_any = _c.eligible_any + elig
      _c.removable = _c.removable + elig
      _c.wall_us_any = _c.wall_us_any + dt
      st.removable = st.removable + elig
      if st.fixture then
         _c.fixture_pulses = _c.fixture_pulses + 1
         _c.fixture_removable = _c.fixture_removable + elig
      end
      local sec = math.floor(_us() / 1000000)
      if sec ~= _burst.sec then
         _burst.sec, _burst.n, _burst.pulses = sec, 0, 0
      end
      _burst.n = _burst.n + elig
      _burst.pulses = _burst.pulses + 1
      if _burst.n > _burst.max then _burst.max = _burst.n end
      if _burst.pulses > _burst.max_pulses then _burst.max_pulses = _burst.pulses end
   else
      _c.pulses_other = _c.pulses_other + 1
      _c.eligible_other = _c.eligible_other + elig
      _c.wall_us_other = _c.wall_us_other + dt
   end
end

-- Pass-through on one controller: count (read-only), then the slot the interval reaches today, timed; rethrow unchanged.
local function _observer(st)
   return function(self, ...)
      local okC, occ, elig, why = pcall(_count, self)
      local t0 = _us()
      local r = { pcall(st.inner, self, ...) }
      local dt = _us() - t0
      if not pcall(_book, st, okC, occ, elig, why, dt) then _c.err = _c.err + 1 end
      if not r[1] then
         _c.pulse_err = _c.pulse_err + 1
         error(r[2], 0)
      end
      return unpack(r, 2, table.maxn(r))
   end
end

-- Instruments one live aura controller of the pinned class; V-094's adapter (or the class body) stays the inner call.
function V539.instrument(sc, cls, tag)
   if type(sc) ~= 'table' or V539._reg[sc] ~= nil then return false end
   if getmetatable(sc) ~= cls then
      _c.foreign = _c.foreign + 1
      return false
   end
   local prev_raw = rawget(sc, '_on_pulse')
   if prev_raw ~= nil and rawget(sc, '_aoc_v094_state') == nil then
      _c.foreign = _c.foreign + 1      -- an instance slot owned by someone else: leave it
      return false
   end
   local st = { sc = sc, prev_raw = prev_raw, inner = prev_raw or rawget(cls, '_on_pulse'), pulses = 0, removable = 0,
                fixture = false, tag = tag }
   st.obs = _observer(st)
   rawset(sc, '_on_pulse', st.obs)
   V539._reg[sc] = st
   _c.instrumented = _c.instrumented + 1
   if prev_raw ~= nil then _c.v094_adapted = _c.v094_adapted + 1 end
   return true
end

function V539.uninstrument(sc)
   local st = V539._reg[sc]
   if st == nil then return false end
   V539._reg[sc] = nil
   if rawget(sc, '_on_pulse') == st.obs then
      rawset(sc, '_on_pulse', st.prev_raw)
      _c.uninstrumented = _c.uninstrumented + 1
      return true
   end
   _c.conflicts = _c.conflicts + 1   -- someone replaced our slot meanwhile: theirs stays
   return false
end

function V539.uninstrument_all()
   local list = {}
   for sc in pairs(V539._reg) do list[#list + 1] = sc end
   local n = 0
   for _, sc in ipairs(list) do if V539.uninstrument(sc) then n = n + 1 end end
   return n
end

-- One aura controller per buff of the aura script on an entity.
function V539.aura_controllers_of(e)
   local out = {}
   local bc = e and e:is_valid() and e:get_component('stonehearth:buffs')
   local buffs = bc and bc:get_buffs()
   if type(buffs) ~= 'table' then return out end
   for uri, b in pairs(buffs) do
      local json = type(b) == 'table' and b._json
      local sc = type(b) == 'table' and b._script_controller
      if sc and type(json) == 'table' and json.script == AURA_SCRIPT then
         out[#out + 1] = { sc = sc, uri = uri }
      end
   end
   return out
end

function V539.scan()
   assert(_live, 'census not live')
   local cls = _class()
   _c.scans = _c.scans + 1
   local added = 0
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      local okE, list = pcall(V539.aura_controllers_of, e)
      if okE then
         for _, x in ipairs(list) do
            _c.seen = _c.seen + 1
            if V539.instrument(x.sc, cls, x.uri) then added = added + 1 end
         end
      end
   end
   return added
end

function V539.mark_fixture(sc)
   local st = V539._reg[sc]
   if st then st.fixture = true end
   return st ~= nil
end

function V539.reset_burst()
   _burst.sec, _burst.n, _burst.pulses, _burst.max, _burst.max_pulses = -1, 0, 0, 0, 0
end

function V539.snapshot()
   local c = {}
   for k, v in pairs(_c) do c[k] = v end
   c.burst_max, c.burst_max_pulses = _burst.max, _burst.max_pulses
   local n_any, n_other = 0, 0
   for sc in pairs(V539._reg) do
      if _removable_tuning(sc._tuning) then n_any = n_any + 1 else n_other = n_other + 1 end
   end
   c.reg_any, c.reg_other = n_any, n_other
   return c
end

------------------------------------------------------------------------------------------------------------------------
-- Bench. scan_stock is ace_aura_buff.lua:11 + :32-66 (the sensor read through get_component instead of :33's
-- add_component, so nothing is ever created); scan_gated differs only in fetching the target's player id when a
-- relation or the enemy emission reads it. Both are read-only; neither adds a buff.
local function scan_stock(self)
   local player_id = radiant.entities.get_player_id(self._entity)
   local sensor_name = self._tuning.sensor_name or 'sight'
   local sl = self._entity:get_component('sensor_list')
   local sensor = sl and sl:get_sensor(sensor_name)
   local enemies_within_range = false
   local target_entities = {}
   if sensor then
      for id, target in sensor:each_contents() do
         if id ~= self._entity:get_id() or self._tuning.affect_self then
            local target_player_id = radiant.entities.get_player_id(target)
            if self._tuning.target_any_player or
                  (not self._tuning.target_enemies and stonehearth.player:are_player_ids_friendly(player_id, target_player_id)) or
                  (self._tuning.target_enemies and stonehearth.player:are_player_ids_hostile(player_id, target_player_id)) then
               local can_target = true
               if self._tuning.target_type then
                  if radiant.entities.get_target_type(target) ~= self._tuning.target_type then
                     can_target = false
                  end
               end
               if not self:_is_within_range(target) then
                  can_target = false
               end
               if can_target then
                  table.insert(target_entities, target)
               end
            end
            if self._tuning.emit_if_enemies_nearby and not enemies_within_range and stonehearth.player:are_player_ids_hostile(player_id, target_player_id) then
               if self:_is_within_range(target) then
                  enemies_within_range = true
               end
            end
         end
      end
   end
   return target_entities, enemies_within_range
end

local function scan_gated(self)
   local player_id = radiant.entities.get_player_id(self._entity)
   local sensor_name = self._tuning.sensor_name or 'sight'
   local sl = self._entity:get_component('sensor_list')
   local sensor = sl and sl:get_sensor(sensor_name)
   local enemies_within_range = false
   local target_entities = {}
   if sensor then
      for id, target in sensor:each_contents() do
         if id ~= self._entity:get_id() or self._tuning.affect_self then
            local any = self._tuning.target_any_player
            local target_player_id = nil
            if not any or self._tuning.emit_if_enemies_nearby then
               target_player_id = radiant.entities.get_player_id(target)
            end
            if any or
                  (not self._tuning.target_enemies and stonehearth.player:are_player_ids_friendly(player_id, target_player_id)) or
                  (self._tuning.target_enemies and stonehearth.player:are_player_ids_hostile(player_id, target_player_id)) then
               local can_target = true
               if self._tuning.target_type then
                  if radiant.entities.get_target_type(target) ~= self._tuning.target_type then
                     can_target = false
                  end
               end
               if not self:_is_within_range(target) then
                  can_target = false
               end
               if can_target then
                  table.insert(target_entities, target)
               end
            end
            if self._tuning.emit_if_enemies_nearby and not enemies_within_range and stonehearth.player:are_player_ids_hostile(player_id, target_player_id) then
               if self:_is_within_range(target) then
                  enemies_within_range = true
               end
            end
         end
      end
   end
   return target_entities, enemies_within_range
end
V539._scan_stock, V539._scan_gated = scan_stock, scan_gated

local function _digest(list, flag)
   local t = {}
   for i, e in ipairs(list) do
      local ok, id = pcall(function() return e:get_id() end)
      t[i] = ok and tostring(id) or '?'
   end
   return table.concat(t, ',') .. '|' .. tostring(flag)
end

-- opts: { reps = scans per controller per block, order = 'ABBAABBA', max = controllers }
function V539.bench(opts)
   opts = opts or {}
   local reps = math.max(1, math.min(200, tonumber(opts.reps) or 20))
   local order = tostring(opts.order or 'ABBAABBA')
   local maxc = math.max(1, math.min(64, tonumber(opts.max) or 16))
   local list, elig_per_round = {}, 0
   for sc, st in pairs(V539._reg) do
      if #list < maxc and _removable_tuning(sc._tuning) and sc._entity and sc._entity:is_valid() then
         local okC, _, elig, why = pcall(_count, sc)
         if okC and why == nil and elig > 0 then
            list[#list + 1] = sc
            elig_per_round = elig_per_round + elig
         end
      end
   end
   local out = { controllers = #list, eligible_per_round = elig_per_round, reps = reps, order = order, mismatches = 0,
                 a_us = 0, b_us = 0, a_scans = 0, b_scans = 0 }
   if #list == 0 then return out end
   for _, sc in ipairs(list) do
      local la, fa = scan_stock(sc)
      local lb, fb = scan_gated(sc)
      if _digest(la, fa) ~= _digest(lb, fb) then out.mismatches = out.mismatches + 1 end
   end
   local blocks = {}
   collectgarbage('stop')
   local okB, errB = pcall(function()
      for k = 1, #order do
         local arm = order:sub(k, k)
         local fn = (arm == 'A') and scan_stock or scan_gated
         local t0 = _us()
         for _ = 1, reps do
            for _, sc in ipairs(list) do fn(sc) end
         end
         local dt = _us() - t0
         if arm == 'A' then out.a_us, out.a_scans = out.a_us + dt, out.a_scans + reps * #list
         else out.b_us, out.b_scans = out.b_us + dt, out.b_scans + reps * #list end
         blocks[#blocks + 1] = arm .. ':' .. tostring(dt)
      end
   end)
   collectgarbage('restart')
   assert(okB, errB)
   out.blocks = table.concat(blocks, ' ')
   -- occupant iterations per arm: every scan of every controller iterates its eligible occupants once
   local iters = (out.a_scans / #list) * elig_per_round
   out.iterations_per_arm = iters
   out.delta_ns_per_occupant = iters > 0 and math.floor(1000 * (out.a_us - out.b_us) / iters + 0.5) or 0
   out.a_ns_per_occupant = iters > 0 and math.floor(1000 * out.a_us / iters + 0.5) or 0
   -- the per-pulse dispatch a fix wrapper would add: MPGate.latched() and one call layer over a no-op
   local n = 20000
   local noop = function() end
   local wrapped = function()
      if MPGate.latched() then return noop() end
      return noop()
   end
   local t0 = _us()
   for _ = 1, n do noop() end
   local e_us = _us() - t0
   t0 = _us()
   for _ = 1, n do wrapped() end
   local d_us = _us() - t0
   out.dispatch_ns = math.floor(1000 * (d_us - e_us) / n + 0.5)
   return out
end

------------------------------------------------------------------------------------------------------------------------
local function _summary(tag)
   log:always('V539CENSUS %s scans=%d seen=%d instrumented=%d v094_adapted=%d foreign=%d pulses[any=%d other=%d early=%d no_sensor=%d] occupants=%d eligible[any=%d other=%d] removable=%d wall_us[any=%d other=%d max=%d] burst_max=%d/s pulses_max=%d/s fixture[pulses=%d removable=%d] err[pulse=%d count=%d book=%d]',
      tag, _c.scans, _c.seen, _c.instrumented, _c.v094_adapted, _c.foreign, _c.pulses_any, _c.pulses_other, _c.early, _c.no_sensor,
      _c.occupants, _c.eligible_any, _c.eligible_other, _c.removable, _c.wall_us_any, _c.wall_us_other, _c.wall_us_max,
      _burst.max, _burst.max_pulses, _c.fixture_pulses, _c.fixture_removable, _c.pulse_err, _c.count_err, _c.err)
end
V539._summary = _summary

function V539.is_live() return _live end

function V539.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v539_census', false) ~= true then
      log:always('PATCH v539_census SKIPPED (default off; census only)')
      return
   end
   local ok, err = pcall(V539.admit)
   log:always('PATCH v539_census %s', ok and 'INSTALLED (read-only: per-instance pass-through on live aura controllers; occupants, removable target getter calls, inclusive pulse wall, burst; no slot or global changed)'
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   _live = true
   pcall(function() require('lib.perf_counters').register('v539', _c) end)
   local period = math.max(10, tonumber(radiant.util.get_config('v539_census_period_s', 60)) or 60)
   local done, interval = false, nil
   interval = radiant.set_realtime_interval('aoc v539 census', period * 1000, function()
      if done then return end
      local okS = pcall(V539.scan)
      if not okS then _c.err = _c.err + 1 end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      _summary(finished and 'FINAL' or 'SUMMARY')
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V539
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d2e11276
