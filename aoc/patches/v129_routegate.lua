--[[
   V129ROUTEGATE -- patrol-route events gated to the owning work
   player (V-129).

   Every 'stonehearth:patrol_route_available' trigger carries the
   owning player (town_patrol_service.lua:247-249; all first-party
   trigger sites route through _trigger_patrol_route_available with a
   player_id -- :62 ownership scan, :87 lease release, :194 add, plus
   ACE's ace_town_patrol_service.lua:189). The listener callback
   (GetPatrolRoute._check_for_patrol_route) ignores the payload, so an
   event for player A re-runs full route selection -- patrollable-
   object fetch plus segment pathfinding -- for EVERY listening entity
   of every player. Selection itself is always keyed on the entity's
   own work player (stock :93 passes get_work_player_id(entity);
   ACE's banner path keys on the same town_player_id,
   ace_town_patrol_service.lua:20-77), so a known-foreign event can
   never produce a usable object for this entity.

   Fix (gate v129_fix, default ON with kill switch): wrap the shared
   callback; a payload whose raw player_id and the entity's work player
   id are both non-empty strings and differ is skipped. Direct calls
   (no payload), a missing work player, an id of any other type on
   either side ('malformed', G-1130) and any unknown shape go stock.
   SP-only per C-720: MPGate.latched() is the first wrapped-body branch
   and delegates to stock before anything else is read. Census (gate
   v129_census) counts own/foreign/missing/direct/malformed without
   skipping.

   Cell (gate v129_cell): mechanical arms on the extracted classifier
   and the wrap -- direct/own/foreign/missing/malformed classification,
   foreign skipped only when the fix is on and the session is SP, an MP
   latch passing through before any work-player read, and count
   bookkeeping.
]]

local V129 = {}

local MPGate = require 'lib.mp_gate'

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v129'))

local _installed = false
local _c = { own = 0, foreign = 0, skipped = 0, missing = 0, direct = 0, malformed = 0, mp = 0 }
V129.counters = _c
local _fix_on = false

-- Seam so the cell can simulate an MP latch.
function V129._mp_latched()
   return MPGate.latched()
end

-- A comparable player id: a non-empty string, the only form the first-party
-- trigger sites and get_work_player_id produce.
local function _valid_id(v)
   return type(v) == 'string' and v ~= ''
end

-- Classify one delivery. Exposed for the cell.
function V129._classify(self, evt)
   if type(evt) ~= 'table' then
      return 'direct'   -- start_thinking timer / resume path / unknown shape
   end
   local pid = rawget(evt, 'player_id')
   if pid == nil then
      return 'direct'
   end
   if not _valid_id(pid) then
      return 'malformed'
   end
   local own = nil
   pcall(function()
      if self._entity and self._entity.is_valid and self._entity:is_valid() then
         own = radiant.entities.get_work_player_id(self._entity)
      end
   end)
   if own == nil then
      return 'missing'
   end
   if not _valid_id(own) then
      return 'malformed'
   end
   if own == pid then
      return 'own'
   end
   return 'foreign'
end

local function _install()
   local GPR = radiant.mods.require('stonehearth.ai.actions.get_patrol_route_action')
   assert(type(GPR) == 'table', 'GetPatrolRoute saknas')
   assert(type(GPR._check_for_patrol_route) == 'function', '_check_for_patrol_route saknas')
   assert(type(radiant.entities.get_work_player_id) == 'function', 'get_work_player_id saknas')
   -- Payload contract pin: the trigger helper must still be the stock
   -- body that sends { player_id = ... }.
   local TP = radiant.mods.require('stonehearth.services.server.town_patrol.town_patrol_service')
   local dt = debug.getinfo(TP._trigger_patrol_route_available, 'S')
   assert(dt.short_src:find('town_patrol_service', 1, true)
      and dt.linedefined == 247 and dt.lastlinedefined == 249,
      '_trigger_patrol_route_available okand kropp: ' .. tostring(dt.short_src) .. ':' .. tostring(dt.linedefined))
   assert(rawget(GPR, '_sperf_v129') == nil, 'already patched')
   GPR._sperf_v129 = true

   -- Composes over V-313's replica (or stock) -- the classifier runs
   -- first, then delegates. Dispatch goes through the class field so
   -- the cell can swap in a counting probe.
   GPR._sperf_v129_old_check = GPR._check_for_patrol_route
   GPR._check_for_patrol_route = function(self, evt)
      -- C-720: multiplayer delegates before the payload or the work player is read.
      if V129._mp_latched() then
         _c.mp = _c.mp + 1
         return GPR._sperf_v129_old_check(self, evt)
      end
      local class = V129._classify(self, evt)
      _c[class] = _c[class] + 1
      if class == 'foreign' and _fix_on then
         _c.skipped = _c.skipped + 1
         -- One bounded receipt per VM at the first real delivery.
         if _c.skipped == 1 then log:always('V129 DELIVERED #1 foreign patrol-route event skipped (stock woke every waiting pathfinder)') end
         return   -- Known-foreign event: selection cannot use it.
      end
      -- Census mode or not foreign: observed and passed through stock.
      return GPR._sperf_v129_old_check(self, evt)
   end
end

local function _run_cell()
   local GPR = radiant.mods.require('stonehearth.ai.actions.get_patrol_route_action')
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   if rawget(GPR, '_sperf_v129') == nil then
      log:always('V129CELL FAIL fails=[fixen inte installerad (v129_fix/v129_census kravs)]')
      return
   end

   local saved_gwp = radiant.entities.get_work_player_id
   local saved_mp = V129._mp_latched
   -- restored after the arms whatever they do: the delegate slot and the fix flag
   local saved_old = GPR._sperf_v129_old_check
   local saved_fix = _fix_on
   local ok, err = pcall(function()
      local own_id = 'player_1'
      local reads = 0
      radiant.entities.get_work_player_id = function() reads = reads + 1; return own_id end
      local ent = { is_valid = function() return true end }

      -- Arm 1: classification matrix.
      check(V129._classify({ _entity = ent }, nil) == 'direct', 'arm1: a direct call is direct')
      check(V129._classify({ _entity = ent }, { player_id = 'player_1' }) == 'own', 'arm1: an own event is own')
      check(V129._classify({ _entity = ent }, { player_id = 'player_2' }) == 'foreign', 'arm1: a foreign event is foreign')
      check(V129._classify({ _entity = nil }, { player_id = 'player_1' }) == 'missing', 'arm1: a dead entity is missing')
      check(V129._classify({ _entity = ent }, { weird = true }) == 'direct', 'arm1: a payload without player_id goes stock')

      -- Arm 7 (G-1130): an id of an unsupported type on either side is malformed and never foreign.
      check(V129._classify({ _entity = ent }, { player_id = false }) == 'malformed', 'arm7: player_id=false is malformed')
      check(V129._classify({ _entity = ent }, { player_id = 2 }) == 'malformed', 'arm7: a number player_id is malformed')
      check(V129._classify({ _entity = ent }, { player_id = '' }) == 'malformed', 'arm7: an empty player_id is malformed')
      own_id = 7
      check(V129._classify({ _entity = ent }, { player_id = 'player_2' }) == 'malformed', 'arm7: a non-string work player is malformed')
      own_id = 'player_1'

      -- Arm 2: wrapped callback -- foreign skipped when fix on + SP.
      -- The stored delegate is swapped for a counting probe during the
      -- wrap arms and restored afterwards.
      local calls = 0
      local inst = setmetatable({ _entity = ent }, { __index = GPR })
      GPR._sperf_v129_old_check = function() calls = calls + 1 end
      local f0, s0 = _c.foreign, _c.skipped
      V129._set_fix_on_for_cell(true)
      V129._mp_latched = function() return false end
      GPR._check_for_patrol_route(inst, { player_id = 'player_2' })
      check(calls == 0 and _c.foreign == f0 + 1 and _c.skipped == s0 + 1,
         'arm2: foreign skippas i SP med fix pa')

      -- Arm 3: MP latch -> stock as the first branch: no classification, no work-player read.
      V129._mp_latched = function() return true end
      local r0, m0, fx0 = reads, _c.mp, _c.foreign
      GPR._check_for_patrol_route(inst, { player_id = 'player_2' })
      check(calls == 1 and reads == r0 and _c.mp == m0 + 1 and _c.foreign == fx0,
         'arm3: an MP latch delegates before any work-player read')

      -- Arm 8 (G-1130): a malformed id reaches stock even with the fix on in SP.
      V129._mp_latched = function() return false end
      local ml0, sk0 = _c.malformed, _c.skipped
      GPR._check_for_patrol_route(inst, { player_id = false })
      check(calls == 2 and _c.malformed == ml0 + 1 and _c.skipped == sk0, 'arm8: player_id=false delegates to stock')

      -- Arm 4: own/direct always pass through.
      GPR._check_for_patrol_route(inst, { player_id = 'player_1' })
      GPR._check_for_patrol_route(inst, nil)
      check(calls == 4, 'arm4: own + direct always go stock')

      -- Arm 5: census mode (fix off) counts foreign but passes through.
      V129._set_fix_on_for_cell(false)
      local f1, s1 = _c.foreign, _c.skipped
      GPR._check_for_patrol_route(inst, { player_id = 'player_2' })
      check(calls == 5 and _c.foreign == f1 + 1 and _c.skipped == s1,
         'arm5: census counts foreign without a skip')

      -- Arm 6 (G-389): a THROWING native openness read must classify
      -- the session MP (fail-open) -- the inner result is never ignored.
      local MPGate = require 'lib.mp_gate'
      local saved_native = MPGate._native_open
      MPGate._native_open = function() error('native nere') end
      local mp_on_fault = MPGate.is_mp_now()
      MPGate._native_open = saved_native
      check(mp_on_fault == true, 'arm6: nativefel klassas MP (fail-open)')
   end)
   GPR._sperf_v129_old_check = saved_old
   _fix_on = saved_fix
   radiant.entities.get_work_player_id = saved_gwp
   V129._mp_latched = saved_mp
   if not ok then
      log:always('V129CELL FAIL err=%s', tostring(err))
      return
   end
   log:always('V129CELL %s arms=8 own=%d foreign=%d skipped=%d missing=%d direct=%d malformed=%d mp=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', _c.own, _c.foreign, _c.skipped, _c.missing, _c.direct, _c.malformed, _c.mp,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- Cell-only seam for the fix flag.
function V129._set_fix_on_for_cell(v)
   _fix_on = v == true
end

function V129.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON since 2026-09-05 (cell green); the 2P residual is N/A by
   -- design under the SP-only MPGate form (G-319).
   local want_fix = radiant.util.get_config('v129_fix', true) == true
   local want_census = radiant.util.get_config('v129_census', false) == true
   local want_cell = radiant.util.get_config('v129_cell', false) == true
   if not (want_fix or want_census or want_cell) then
      log:always('PATCH v129_fix SKIPPED (kill switch mods.aoc.v129_fix=false)')
      return
   end
   _fix_on = want_fix
   local ok, err = pcall(_install)
   log:always('PATCH v129_fix %s%s',
      ok and (want_fix and 'INSTALLED (foreign patrol-route events gated, sp-only)'
              or 'INSTALLED (census-only, ingen skip)') or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if ok then
      pcall(function()
         local PC = require 'lib.perf_counters'
         PC.register('v129', _c)
      end)
   end
   if ok and want_cell then
      radiant.set_realtime_timer('sperf v129 cell', 45000, function()
         local okc, errc = pcall(_run_cell)
         if not okc then
            log:always('V129CELL FAIL err=%s', tostring(errc))
         end
      end)
   end
end

return V129
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f1bc5f59
