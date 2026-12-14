--[[
   The healer's evaluator FindHealableTargetObserver:_calculate_target_cost_benefit has two shipped bodies, and the
   module follows the one it finds in the class slot (V688.variant):
     ace     ACE 0.9.6.22's own (monkey_patches/ace_find_healable_target_observer.lua:138-194), mixed over stock's;
     stock   stock's (find_healable_target_observer.lua:558-613), without ACE.
   The stock text below is the original contract and still holds for the stock body. "Under ACE's body" at the end
   says what ACE 0.9.6.22 changed and what each of the four gates does there.

   V-688: FindHealableTargetObserver:_calculate_target_cost_benefit (stock find_healable_target_observer.lua:558-613)
   checks validity, sight, mob and suspension, then reads target_mob:get_world_grid_location() (:583) and feeds it to
   Point3(...) / closest_point:distance_to(...) (leash, :588-590) and entity_location:distance_to(...) (:598). A target
   whose mob is momentarily out of the world (location nil), or a healer whose own location is nil, makes those native
   calls throw ("no overload" / index nil), which aborts the whole score update (C933: stock :600 <- v406 :133 <-
   _update_heal_score :308).

   Fix (gate v688_fix, default ON since its golem-undeployment fix/control cells 213147/213418; kill switch
   mods.aoc.v688_fix=false): when either location is nil, return 0 -- the same "not a
   candidate right now" value stock already returns for an unseen, mob-less or suspended target. Wherever stock returns
   a value this is identical: every non-negative path with a nil location throws in stock, and the only one that does
   not (negative heal score without a leash) already returns 0. The target stays in the table with score 0. A target
   or healer without a world position is outside the healer's sight sensor; when it is placed again the sensor's
   on_added handler (activate :38-46) re-scores every tabled target it sees (_update_target_score + _check_for_target),
   and health events re-score through _update_heal_score. No owned wake is added (G-1074 removed that form); the native
   cell binds the sensor re-entry on the real observer and score table.

   A narrow wrapper on the class slot, not a body replica: it repeats stock's side-effect-free early exits in stock order
   only to decide whether stock would reach the location read; the original runs for every call with both locations.
   With a nil healer location and a leash the outcome (0 or throw) depends on the leash penalty, so 0 is returned
   without a receipt.
   SP only: once MPGate latches, the original runs. One bounded DELIVERED row the first time a real (non-cell) call
   returns 0 where stock would have thrown.

   V-708 (gate v708_fix, needs v688_fix; Alviun 2026-10-29: a fix path is fixed even for a small gain): with a heal
   scalar of exactly 0 (ACE _get_target_score below the threshold, incapacitated or rescued), both locations known and
   no leash or a leash with a cube and a center, stock returns 0 on every path that does not throw: the leash penalty
   is a distance times a positive multiplier, so 0 - penalty is below 0 (returns 0) or exactly 0 (then 0 / distance with
   distance >= 8). Grid points and leash corners are integers, so no NaN enters. The wrapper then answers 0 without
   running the original a second time with its leash projection and distances (Ottoman, 360 s valid window: 65 % of
   the healer's evaluator calls, about 7 us/s bound). Every other input keeps the path above, so stock's errors stay.

   V-940 (gate v940_fix, needs v688_fix): a 'modify' of the target table can run after the target's value is gone;
   _update_target_score (:357-360) then passes heal_score nil and stock throws at :595 (heal_score - leash_penalty;
   cells_control_20261102_060435, a raid in Alviun's town). Where stock would reach that line the wrapper returns 0 (not
   a candidate, the value stock gives an unseen target); where stock exits earlier it runs unchanged.

   V-1011 (gate v1011_fix, default on, needs v688_fix; kill switch mods.aoc.v1011_fix=false): for a target stock
   accepts, the wrapper has already run stock's exits (:559-581) and read the target location (:583) and the leash
   (:586) when it hands the call to the original, which runs and reads all of it a second time. With the gate on, the
   rest of the shipped body (:584-612: leash penalty, score, distance) runs here on the location and leash already
   read. The body is certified by the hash pin; the multiplier it captured at load cannot be read (the sandbox has no
   debug.getupvalue), so the pinned body reports it once at install: one run on staged objects whose answer is
   multiplier / 8. A multiplier that is not a positive number, or a fault in that run, leaves the gate off. A fault in
   those lines during play (a malformed leash, a foreign location object) runs the original, which raises its own
   error.

   Under ACE's body (ACE 0.9.6.22, :138-194). ACE reads the target location between the mob and the suspension test
   (:153), computes the leash penalty only with a target location (:165) and the distance only with both locations
   (:179), and returns the score undivided when there is no distance (:189-193). Nothing throws on a missing location
   any more, but a target or a healer without a world position is answered with the whole heal score (80 where a
   placed neighbour gets 80 / 8), so the candidate that cannot be reached outranks every one that can; and :173 still
   subtracts from a heal value that is already gone. With both locations known ACE's lines give stock's numbers.
     V-688   past ACE's exits (:139-160), a target without a world position scores 0, and so does every target of a
             healer without one: not a candidate right now, the value ACE itself gives an unseen, mob-less or
             suspended target. Every call with both locations runs ACE's body (or its lines, V-1011) unchanged. The
             receipt is written where ACE's own answer was certainly positive: a positive heal score, and for the
             healer no leash (with a leash the penalty decides and is not computed here). The target stays in the
             table with score 0; when it is placed again the sight sensor's on_added (stock activate :38-46, which
             ACE's activate :10-15 calls) scores it anew through this wrapper with its location, and a health event
             does the same through _update_heal_score.
     V-940   a nil heal value past ACE's exits scores 0 instead of the arithmetic error at :173.
     V-708   a zero heal scalar with both locations and no leash, or a leash with a cube and a center, is 0 on every
             path of ACE's body that does not throw, as on stock's.
     V-1011  the rest of ACE's body (:162-193) runs on the location and leash already read; its multiplier is
             reported by ACE's body in the same staged run.
]]

local MPGate = require 'lib.mp_gate'

local V688 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v688'))
local _installed = false

local FHO_FILE = 'ai/observers/find_healable_target_observer.lua'
local ACE_FILE = 'monkey_patches/ace_find_healable_target_observer.lua'
V688.PIN = { FHO_FILE, 558, 613, 'f401a6c3:1488' }       -- stonehearth release-949 SHA 8B13FF52...
V688.PIN_ACE = { ACE_FILE, 138, 194, '9225bc8b:1660' }   -- ACE 0.9.6.22
V688.variant = nil   -- 'ace' | 'stock', the body arm found in the slot

local _c = { calls = 0, nil_target = 0, nil_self = 0, delegated_mp = 0, cell_guarded = 0, delivered = 0, receipt_err = 0,
             v708_zero = 0, v708_delivered = 0, v940_nil = 0, v940_delivered = 0, v1011_tail = 0, v1011_fault = 0 }
V688.counters = _c
V688._cell_ids = {}   -- observer entity ids a cell drives (cell_* counters only, no receipt)
V688._v708_on = false
V688._v940_on = false
V688._v1011_on = false
V688._tail = nil   -- V-1011: stock :584-612 with the pinned body's multiplier, set by arm_tail

function V688.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V688.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V688._matches = _matches

-- Stock's early exits (:559-581) in stock order: true when stock reaches the location read at :583.
local function _reaches_location(self, target)
   if not target or not target:is_valid() then return false end
   if not self._sight_sensor:contains_contents(target:get_id()) then
      if target ~= self._combat_state:get_primary_target(self._entity) then return false end
   end
   local mob = target:get_component('mob')
   if not mob then return false end
   if radiant.entities.is_entity_suspended(target) then return false end
   return true, mob
end

local function _cell(self)
   local e = rawget(self, '_entity')
   return e ~= nil and V688._cell_ids[e:get_id()] == true
end

-- instead: what the shipped body did there (stock threw; ACE answered the heal score without dividing by a distance)
local function _book(self, which, instead)
   if _cell(self) then
      _c.cell_guarded = _c.cell_guarded + 1
      return
   end
   if which == 'target' then _c.nil_target = _c.nil_target + 1 else _c.nil_self = _c.nil_self + 1 end
   if _c.delivered == 0 then
      _c.delivered = 1
      if not pcall(function()
         log:always('V688 DELIVERED #1 healer score returned 0 instead of %s: the %s had no world position', instead or 'throwing', which)
      end) then _c.receipt_err = _c.receipt_err + 1 end
   end
end

-- Returns the wrapper and, second, the setter of its V-1011 tail (nil until arm_tail hands it one for this orig).
function V688.make_wrapper(orig)
   local tail = nil
   return function(self, entity_location, target, heal_score)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return orig(self, entity_location, target, heal_score)
      end
      _c.calls = _c.calls + 1
      if heal_score == nil and V688._v940_on then
         -- V-940: a target's table value is already gone when its 'modify' runs (_update_target_score :359-360); stock
         -- reaches :595 with nil and throws. Not a candidate: 0. Where stock exits earlier it returns 0 anyway.
         if not _reaches_location(self, target) then return orig(self, entity_location, target, heal_score) end
         _c.v940_nil = _c.v940_nil + 1
         if _c.v940_delivered == 0 and not _cell(self) then
            _c.v940_delivered = 1
            pcall(function() log:always('V940 DELIVERED #1 a healer scored a target whose heal value was already gone as 0 instead of throwing') end)
         end
         return 0
      end
      if type(heal_score) ~= 'number' then return orig(self, entity_location, target, heal_score) end
      local reaches, mob = _reaches_location(self, target)
      if not reaches then return orig(self, entity_location, target, heal_score) end
      local loc = mob:get_world_grid_location()
      local leash = self._combat_state:get_leash_data()
      if loc == nil then
         -- stock throws at Point3(nil) (leash) or distance_to(nil); only no-leash with a negative score returns 0 first
         if leash or heal_score >= 0 then
            _book(self, 'target')
            return 0
         end
         return orig(self, entity_location, target, heal_score)
      end
      if entity_location == nil then
         -- stock returns 0 when heal_score - leash_penalty < 0, otherwise indexes the nil healer location (:598)
         if not leash and heal_score >= 0 then
            _book(self, 'healer')
         end
         return 0
      end
      -- V-708: a zero heal scalar scores 0 on every non-throwing stock path; skip the second pass and its geometry
      if heal_score == 0 and V688._v708_on and (leash == nil or (leash.cube ~= nil and leash.center ~= nil)) then
         _c.v708_zero = _c.v708_zero + 1
         if _c.v708_delivered == 0 and not _cell(self) then
            _c.v708_delivered = 1
            pcall(function() log:always('V708 DELIVERED #1 a healer scored a target that needs no healing without its distances') end)
         end
         return 0
      end
      -- V-1011: stock's exits ran above and both locations are known; the rest of the body on what was read
      if tail ~= nil then
         local ok, score = pcall(tail, entity_location, loc, leash, heal_score)
         if ok then
            _c.v1011_tail = _c.v1011_tail + 1
            return score
         end
         _c.v1011_fault = _c.v1011_fault + 1
      end
      return orig(self, entity_location, target, heal_score)
   end, function(fn) tail = fn end
end

-- ACE's early exits (:139-160) in ACE's order, the target location read where ACE reads it (:153): true and that
-- location when ACE goes on to the leash and the score.
local function _reaches_score_ace(self, target)
   if not target or not target:is_valid() then return false end
   if not self._sight_sensor:contains_contents(target:get_id()) then
      if target ~= self._combat_state:get_primary_target(self._entity) then return false end
   end
   local mob = target:get_component('mob')
   if not mob then return false end
   local loc = mob:get_world_grid_location()
   if radiant.entities.is_entity_suspended(target) then return false end
   return true, loc
end

-- The wrapper over ACE 0.9.6.22's body and, second, the setter of its V-1011 tail (as make_wrapper).
function V688.make_wrapper_ace(orig)
   local tail = nil
   return function(self, entity_location, target, heal_score)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return orig(self, entity_location, target, heal_score)
      end
      _c.calls = _c.calls + 1
      if heal_score == nil and V688._v940_on then
         -- V-940: ACE subtracts from the missing value at :173 and throws. Not a candidate: 0. Where ACE exits
         -- earlier it returns 0 itself.
         if not _reaches_score_ace(self, target) then return orig(self, entity_location, target, heal_score) end
         _c.v940_nil = _c.v940_nil + 1
         if _c.v940_delivered == 0 and not _cell(self) then
            _c.v940_delivered = 1
            pcall(function() log:always('V940 DELIVERED #1 a healer scored a target whose heal value was already gone as 0 instead of throwing') end)
         end
         return 0
      end
      if type(heal_score) ~= 'number' then return orig(self, entity_location, target, heal_score) end
      local reaches, loc = _reaches_score_ace(self, target)
      if not reaches then return orig(self, entity_location, target, heal_score) end
      local leash = self._combat_state:get_leash_data()
      if loc == nil then
         -- ACE skips the leash (:165) and the distance (:179) and answers the heal score whole
         if heal_score > 0 then _book(self, 'target', 'the undivided heal score') end
         return 0
      end
      if entity_location == nil then
         -- ACE answers heal_score - leash_penalty without a distance (:179-193); the penalty is not computed here
         if not leash and heal_score > 0 then _book(self, 'healer', 'the undivided heal score') end
         return 0
      end
      -- V-708: a zero heal scalar scores 0 on every non-throwing path of ACE's body; skip the second pass and its geometry
      if heal_score == 0 and V688._v708_on and (leash == nil or (leash.cube ~= nil and leash.center ~= nil)) then
         _c.v708_zero = _c.v708_zero + 1
         if _c.v708_delivered == 0 and not _cell(self) then
            _c.v708_delivered = 1
            pcall(function() log:always('V708 DELIVERED #1 a healer scored a target that needs no healing without its distances') end)
         end
         return 0
      end
      -- V-1011: ACE's exits ran above and both locations are known; the rest of the body on what was read
      if tail ~= nil then
         local ok, score = pcall(tail, entity_location, loc, leash, heal_score)
         if ok then
            _c.v1011_tail = _c.v1011_tail + 1
            return score
         end
         _c.v1011_fault = _c.v1011_fault + 1
      end
      return orig(self, entity_location, target, heal_score)
   end, function(fn) tail = fn end
end

-- V-1011: ACE :162-193 line for line, on a target location and leash the caller has read.
local function _make_tail_ace(mult, Point3)
   return function(entity_location, target_location, leash, heal_score)
      local leash_penalty
      if leash and target_location then
         local projected_point = Point3(target_location)
         projected_point.y = leash.center.y
         local closest_point = leash.cube:get_closest_point(projected_point)
         leash_penalty = closest_point:distance_to(target_location) * mult
      else
         leash_penalty = 0
      end
      local score = heal_score - leash_penalty
      if score < 0 then
         return 0
      end

      local distance
      if entity_location and target_location then
         distance = entity_location:distance_to(target_location)
      end
      if distance and distance < 8 then
         distance = 8
      end

      if distance and distance ~= 0 then
         score = score / distance
      end

      return score
   end
end

-- V-1011: stock :584-612 line for line, on a target location and leash the caller has read.
local function _make_tail(mult, Point3)
   return function(entity_location, target_location, leash, heal_score)
      local leash_penalty
      if leash then
         local projected_point = Point3(target_location)
         projected_point.y = leash.center.y
         local closest_point = leash.cube:get_closest_point(projected_point)
         leash_penalty = closest_point:distance_to(target_location) * mult
      else
         leash_penalty = 0
      end
      local score = heal_score - leash_penalty
      if score < 0 then
         return 0
      end

      local distance = entity_location:distance_to(target_location)
      if distance < 8 then
         distance = 8
      end

      if distance ~= 0 then
         score = score / distance
      end

      return score
   end
end

-- V-1011: the multiplier the pinned body captured at load, reported by the body itself. Staged objects: a seen,
-- valid target at a real point, a leash whose closest point answers a distance of -1 and a healer 8 away, heal
-- score 0: the penalty is -multiplier, the score multiplier, the answer multiplier / 8 (stock :591-609, ACE
-- :169-190).
local function _probe_mult(orig)
   local Point3 = _radiant.csg.Point3
   local at = Point3(0, 0, 0)
   local mob = { get_world_grid_location = function() return at end }
   local target = { is_valid = function() return true end, get_id = function() return 0 end,
                    get_component = function(_, name) if name == 'mob' then return mob end end }
   local leash = { center = at, cube = { get_closest_point = function() return { distance_to = function() return -1 end } end } }
   local shell = { _sight_sensor = { contains_contents = function() return true end },
                   _combat_state = { get_primary_target = function() return nil end, get_leash_data = function() return leash end } }
   local r = orig(shell, { distance_to = function() return 8 end }, target, 0)
   assert(type(r) == 'number' and r > 0 and r < math.huge, 'the pinned body reported no positive leash multiplier: ' .. tostring(r))
   return r * 8, Point3
end

function V688.arm_tail()
   assert(V688.orig ~= nil and V688._set_tail ~= nil, 'v688 is not armed')
   local mult, Point3 = _probe_mult(V688.orig)
   V688._leash_mult = mult
   V688._tail = (V688.variant == 'ace' and _make_tail_ace or _make_tail)(mult, Point3)
   V688._set_tail(V688._tail)
end

function V688.arm(FHO)
   assert(type(FHO) == 'table', 'FindHealableTargetObserver missing')
   assert(rawget(FHO, '_aoc_v688') == nil, 'already patched')
   local orig = rawget(FHO, '_calculate_target_cost_benefit')
   local variant = 'ace'
   local ok, why_ace = _matches(orig, V688.PIN_ACE)
   if not ok then
      local why
      variant = 'stock'
      ok, why = _matches(orig, V688.PIN)
      assert(ok, '_calculate_target_cost_benefit is not the pinned stock body: ' .. tostring(why) .. ' (nor ACE\'s: ' .. tostring(why_ace) .. ')')
   end
   V688.orig = orig
   V688.variant = variant
   if variant == 'ace' then
      V688.wrapper, V688._set_tail = V688.make_wrapper_ace(orig)
   else
      V688.wrapper, V688._set_tail = V688.make_wrapper(orig)
   end
   rawset(FHO, '_calculate_target_cost_benefit', V688.wrapper)
   rawset(FHO, '_aoc_v688', true)
end

function V688.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v688_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v688_fix', true) == false then
      log:always('PATCH v688_fix SKIPPED (kill switch mods.aoc.v688_fix=false)')
      log:always('PATCH v708_fix SKIPPED (needs v688_fix)')
      log:always('PATCH v940_fix SKIPPED (needs v688_fix)')
      log:always('PATCH v1011_fix SKIPPED (needs v688_fix)')
      return
   end
   local ok, err = pcall(function()
      V688.arm(radiant.mods.require('stonehearth.ai.observers.find_healable_target_observer'))
   end)
   log:always('PATCH v688_fix %s', ok and 'INSTALLED (healer score returns 0 for a target or healer without a world position; MP delegates)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then pcall(function() require('lib.perf_counters').register('v688', _c) end) end
   if not ok then
      log:always('PATCH v708_fix SKIPPED (needs v688_fix)')
   elseif radiant.util.get_config('v708_fix', true) == false then
      log:always('PATCH v708_fix SKIPPED (kill switch mods.aoc.v708_fix=false)')
   else
      V688._v708_on = true
      log:always('PATCH v708_fix INSTALLED (a healer scores a target with heal scalar 0 as 0 without its leash and distance geometry)')
   end
   if not ok then
      log:always('PATCH v940_fix SKIPPED (needs v688_fix)')
   elseif radiant.util.get_config('v940_fix', true) == false then
      log:always('PATCH v940_fix SKIPPED (kill switch mods.aoc.v940_fix=false)')
   else
      V688._v940_on = true
      log:always('PATCH v940_fix INSTALLED (a healer scores a target whose heal value is already gone as 0 instead of throwing)')
   end
   if not ok then
      log:always('PATCH v1011_fix SKIPPED (needs v688_fix)')
   elseif radiant.util.get_config('v1011_fix', true) == false then
      log:always('PATCH v1011_fix SKIPPED (kill switch mods.aoc.v1011_fix=false)')
   else
      local okT, errT = pcall(V688.arm_tail)
      V688._v1011_on = okT
      log:always('PATCH v1011_fix %s', okT and 'INSTALLED (a healer scores an accepted target on the location and leash it has read, without the second target check; MP delegates)'
         or ('SKIPPED err=' .. tostring(errT)))
   end
end

return V688
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5afc7cca
