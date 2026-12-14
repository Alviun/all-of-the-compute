--[[
   V-534 (gate v534_fix, default ON since 2026-09-18 under the C-720 fix-closure rule after the batch243/245/246
   fix + control pairs, Codex reviews afterwards; kill switch
   mods.aoc.v534_fix=false; blue contract G-913 2026-09-11): stock AvoidThreateningEntities
   (ai/observers/avoid_threatening_entities_observer.lua) clears only its hostility cache when a population's
   amenity changes (:120-126) and never re-classifies the tracked threat rows (:146-156 adds, :258-265 removes on
   sensor exit or a menace drop). A worker that tracked a hostile NPC keeps its row after the NPC's faction turned
   friendly; the next queued location callback (:182-184 -> :304-327) or the panic-completion check (:163-168 ->
   :329-354) re-arms fear from that friendly entity without asking hostility again.

   Fix (Codex's decisive design, no new listener, timer or sweep): the threat is re-validated at the moment of
   consumption only. An explicit `_check_avoid_entity(threat)` keeps the shipped `_currently_avoiding` early return
   FIRST (exactly one panic getter), then requires the threat to be valid, still owned by this observer's tracker
   for that id, the same entity the tracker holds, and currently `_is_threatening` (which reads the live hostility
   through the shipped cache that amenity_changed already clears); otherwise it returns without writing. The
   no-target selector is the exact stock ranking body with the same predicate in front of the scoring. Rows that
   fail stay in the table until the shipped sensor/menace removal (nothing is unobserved during ranking, no tie
   reorder, no global panic cleared, set_panicking_from(nil) never called). Active panic, including one owned by
   another observer, is left alone exactly as stock.

   Ownership: activate is wrapped to own a per-instance generation bit (set before the original's callbacks run,
   cleared after an activation failure); the certified user destroy (__user_destroy, unclasslib's name for the
   file's `destroy`) marks the generation inactive before delegating, so a callback queued past destroy does
   nothing; a native cleanup failure propagates with the trackers as the original left them. An observer that
   activated before the install has no generation and runs the shipped bodies. MPGate.latched() first in every
   wrapper delegates to the original.

   Certification: every stock body the fix replaces or relies on, plus the current k3 owner of the threat rows
   (V120's _observe_threat replica and the captured stock original), by file + span + body hash (string.dump minus
   the chunkname, the V-489 form); any drift keeps stock with one SKIPPED row that prints the read hash.

   Receipt: one bounded `V534 DELIVERED #1` the first time a natural consumption refused a re-arm the shipped body
   would have written (explicit threat inside its avoidance distance, or a filtered row that stock's ranking would
   have chosen); cell-driven deliveries go to cell_prevented through V534._cell_active.
]]

local MPGate = require 'lib.mp_gate'

local V534 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v534'))
local _installed = false
local _c = { activations = 0, activation_errors = 0, destroys = 0, delegated_mp = 0, legacy = 0, inactive_suppressed = 0,
   checks = 0, explicit = 0, explicit_refused = 0, refused_invalid = 0, refused_untracked = 0, refused_mismatch = 0,
   refused_not_threatening = 0, rankings = 0, ranked_out = 0, ranking_changed = 0, avoided = 0,
   prevented = 0, cell_prevented = 0, delivered = 0 }
V534.counters = _c
V534._cell_active = false

local FILE = 'avoid_threatening_entities_observer.lua'
local K3_FILE = 'v120_wins.lua'
-- stock file spans + body hashes (release-949 avoid_threatening_entities_observer.lua
-- A66A56D4639AE3AE97BE7130A2A7DAC2338CD2B5E35029215A11E7462BE4E2FF); tools/tests/v534_threat_revalidate.test.lua
-- recomputes them from the reference file through the game's Lua DLL
local PINS = {
   activate = { 47, 72, 'be874718:1096' },
   __user_destroy = { 74, 82, 'c38e335b:431' },
   _add_sensor_trace = { 91, 108, '7a3f9675:926' },
   _add_amenity_trace = { 120, 127, '35f68d11:542' },
   _on_added_to_sensor = { 146, 157, '2ea8a021:407' },
   _on_panic_changed = { 163, 168, '5384277b:321' },
   _on_courage_changed = { 170, 180, 'd5db0c92:517' },
   _on_threat_location_changed = { 182, 184, '5e26e7d0:141' },
   _on_threat_menace_changed = { 186, 192, '71d9f2ee:292' },
   _is_threatening = { 194, 214, '4d2336fd:694' },
   _is_hostile = { 216, 233, 'c251fe65:590' },
   _unobserve_threat = { 258, 265, 'c30f6b58:215' },
   _get_threat_ratio = { 274, 276, '64b6b7e5:265' },
   _get_avoidance_distance_sq = { 278, 281, '5252afef:286' },
   _check_avoid_entity = { 304, 327, '04d732be:644' },
   _get_entity_to_avoid = { 329, 354, 'e7174b18:924' },
   _avoid_entity = { 356, 358, 'c547d105:218' },
   _currently_avoiding = { 360, 363, 'dfbcd58b:268' },
   _sperf_old__observe_threat = { 235, 256, 'bb4d2cca:1155' },   -- the stock original k3 captured
}
-- the current k3 owner of every threat row (aoc/patches/v120_wins.lua _k3_menace_listener_fix)
local K3_PIN = { 63, 87, '5e2aa3fa:1160' }

-- Lua 5.1 dump layout: 12-byte header, then the top-level prototype whose first field is the source string
-- (size_t length + bytes); nested protos carry an empty source. Skipping that string makes the checksum
-- independent of the load path while it still covers code, constants, line info, upvalue names and nested closures.
function V534.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for i = 1, #body do
      h = (h * 33 + body:byte(i)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name, file, p)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) .. '.lua' == file and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V534.body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
   return fn
end

-- per-instance generation; weak keys so a destroyed observer never pins its own record
local _gen = setmetatable({}, { __mode = 'k' })

-- private replica of the file-local helper (:283-302)
local function distance_sq_between(entity_a, entity_b)
   local mob_b = entity_b:get_component('mob')
   if not mob_b then
      return radiant.math.INFINITY
   end
   local mob_a = entity_a:get_component('mob')
   if not mob_a then
      return radiant.math.INFINITY
   end
   local point_b = mob_b:get_world_location()
   if not point_b then
      return radiant.math.INFINITY
   end
   local point_a = mob_a:get_world_location()
   if not point_a then
      return radiant.math.INFINITY
   end

   return point_a:distance_to_squared(point_b)
end

local function _receipt(self, threat, how)
   if V534._cell_active then
      _c.cell_prevented = _c.cell_prevented + 1
      return
   end
   _c.prevented = _c.prevented + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V534 DELIVERED #1 %s: %s no longer counts as a threat to %s, so the shipped re-arm of fear was refused (the tracked row stays until the sensor or menace path removes it)',
         how, tostring(threat), tostring(self._entity))
   end
end

-- Why an explicit threat may not be consumed, or nil when it may (the contract's generation+tracker+live test).
function V534._explicit_refusal(self, threat)
   if not threat:is_valid() then
      _c.refused_invalid = _c.refused_invalid + 1
      return 'invalid'
   end
   local id = threat:get_id()
   local tracked = self._threats and self._threats[id]
   if not tracked then
      _c.refused_untracked = _c.refused_untracked + 1
      return 'untracked'
   end
   if tracked:get_threat() ~= threat then
      _c.refused_mismatch = _c.refused_mismatch + 1
      return 'mismatch'
   end
   if not self:_is_threatening(threat, id) then
      _c.refused_not_threatening = _c.refused_not_threatening + 1
      return 'not_threatening'
   end
   return nil
end

-- exact replica of :304-327 with the explicit-threat predicate AFTER the original early return
function V534._check_avoid_entity(self, threat)
   if self:_currently_avoiding() then
      -- already executing
      return
   end

   if threat then
      _c.explicit = _c.explicit + 1
      local why = V534._explicit_refusal(self, threat)
      if why then
         _c.explicit_refused = _c.explicit_refused + 1
         if why ~= 'invalid' then
            -- the shipped body would have panicked only inside the avoidance distance (the same reads it makes)
            local d_sq = distance_sq_between(threat, self._entity)
            local a_sq = self:_get_avoidance_distance_sq(self:_get_threat_ratio(threat))
            if not (d_sq and a_sq and d_sq > a_sq) then
               _receipt(self, threat, 'explicit ' .. why)
            end
         end
         return
      end
      -- checking this entity only
      local threat_distance_sq = distance_sq_between(threat, self._entity)
      local threat_ratio = self:_get_threat_ratio(threat)
      local avoidance_distance_sq = self:_get_avoidance_distance_sq(threat_ratio)

      if threat_distance_sq and avoidance_distance_sq and threat_distance_sq > avoidance_distance_sq then
         return
      end
   else
      -- check all threats in sensor range
      threat = self:_get_entity_to_avoid()
   end

   if threat then
      _c.avoided = _c.avoided + 1
      self:_avoid_entity(threat)
   end
end

-- exact replica of :329-354 with the current-threat predicate before the scoring; the shipped choice is shadowed
-- only to detect a changed outcome (the same attribute/distance reads the shipped body makes for valid rows)
function V534._get_entity_to_avoid(self)
   local greatest_threat = nil
   local greatest_threat_score = nil
   local shipped_threat = nil
   local shipped_score = nil

   for id, threat_tracker in pairs(self._threats) do
      local threat = threat_tracker:get_threat()

      -- if not valid, we'll wait for the sensor to remove it
      if threat:is_valid() then
         local current = self:_is_threatening(threat, id)
         if not current then
            _c.ranked_out = _c.ranked_out + 1
         end
         local threat_distance_sq = distance_sq_between(threat, self._entity)
         local threat_ratio = self:_get_threat_ratio(threat)
         local avoidance_distance_sq = self:_get_avoidance_distance_sq(threat_ratio)

         if threat_distance_sq <= avoidance_distance_sq then
            local threat_score = threat_ratio / math.sqrt(threat_distance_sq)

            if current and (not greatest_threat or threat_score > greatest_threat_score) then
               greatest_threat = threat
               greatest_threat_score = threat_score
            end
            if not shipped_threat or threat_score > shipped_score then
               shipped_threat = threat
               shipped_score = threat_score
            end
         end
      end
   end

   if shipped_threat ~= greatest_threat then
      _c.ranking_changed = _c.ranking_changed + 1
      _receipt(self, shipped_threat, 'ranking')
   end
   return greatest_threat
end

-- Wraps the live observer class; exposed for the offline test.
function V534._wrap(Obs)
   assert(type(Obs) == 'table', 'observer class missing')
   assert(rawget(Obs, '_aoc_v534') == nil, 'already patched')
   for name, p in pairs(PINS) do
      _pin(rawget(Obs, name), name, FILE, p)
   end
   _pin(rawget(Obs, '_observe_threat'), '_observe_threat (k3)', K3_FILE, K3_PIN)
   -- unclasslib keeps the user's destroy as a raw __user_destroy and reaches its dispatcher through the class chain:
   -- the raw 'destroy' slot is absent on the live class (batch210 2026-09-18, the offline stub had it raw). Require
   -- the user hook raw (that is the slot wrapped below) and the dispatcher reachable.
   assert(rawget(Obs, '__user_destroy') ~= nil and type(Obs.destroy) == 'function', 'unclass destroy slots missing')
   local old_activate = Obs.activate
   local old_destroy = Obs.__user_destroy
   local old_check = Obs._check_avoid_entity
   local old_get = Obs._get_entity_to_avoid
   Obs._aoc_v534 = true

   Obs.activate = function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_activate(self)
      end
      -- the bit exists before the original's sensor replay can deliver a callback
      local g = { active = true }
      _gen[self] = g
      _c.activations = _c.activations + 1
      local ok, err = pcall(old_activate, self)
      if not ok then
         g.active = false
         _c.activation_errors = _c.activation_errors + 1
         error(err, 0)
      end
   end

   Obs.__user_destroy = function(self)
      if MPGate.latched() then
         return old_destroy(self)
      end
      local g = _gen[self]
      if g then
         g.active = false
         _c.destroys = _c.destroys + 1
      end
      -- a native cleanup failure propagates; the trackers stay as the original left them
      return old_destroy(self)
   end

   Obs._check_avoid_entity = function(self, threat)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_check(self, threat)
      end
      local g = _gen[self]
      if not g then
         _c.legacy = _c.legacy + 1
         return old_check(self, threat)
      end
      if not g.active then
         _c.inactive_suppressed = _c.inactive_suppressed + 1
         return
      end
      _c.checks = _c.checks + 1
      return V534._check_avoid_entity(self, threat)
   end

   Obs._get_entity_to_avoid = function(self)
      if MPGate.latched() then
         return old_get(self)
      end
      local g = _gen[self]
      if not g then
         return old_get(self)
      end
      if not g.active then
         return nil
      end
      _c.rankings = _c.rankings + 1
      return V534._get_entity_to_avoid(self)
   end
end

function V534._generation_of(observer)
   return _gen[observer]
end

local function _install()
   local Obs = radiant.mods.require('stonehearth.ai.observers.avoid_threatening_entities_observer')
   V534._wrap(Obs)
end

function V534.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v534_fix', true) == false then
      log:always('PATCH v534_fix SKIPPED (kill switch mods.aoc.v534_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v534_fix %s', ok and 'INSTALLED (tracked threats re-validated at consumption: valid, still this observer\'s tracker entity and currently threatening; no-target ranking filters the same way; active panic and k3 row ownership untouched; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v534', _c) end)
   end
end

return V534
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3f6d6b7e
