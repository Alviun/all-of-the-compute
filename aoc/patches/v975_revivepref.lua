--[[
   V-975 The healer's preference for a patient close to being revived works again (gate v975_fix, default on since its
   fix/control cells c123; kill switch mods.aoc.v975_fix=false; server, MPGate first; the game without ACE only).

   The patient rating of the medicine healer (stock heal_entity_action.lua:34-68) gives 0.7 + level * 0.3 to a
   hearthling "who would probably be revived by this healing" and 0.2 + level * 0.55 otherwise, with
   MIN_GUTS_PERCENTAGE_TO_PREFER = 90 (:9). The guts share it compares is value / max (:43), between 0 and 1, so the
   preferred branch is never taken.

   ACE's override of that action and its magic healer (heal_entity_action.lua and heal_entity_with_magic_action.lua
   :34-67, get_percentage of expendable_resources_component.lua:106-108) carried the same 90 up to 0.9.6.21b. ACE
   0.9.6.22 compares with 0.9 (:9 of both files), which is this fix: under ACE nothing is installed. The two rating
   bodies compile to the same bytes in both versions (the constant is an upvalue), so no pin could tell them apart.

   Fix (without ACE): the compound's patient search keeps its activity; its rating_fn (pinned) is wrapped so that a
   hearthling whose guts share is at least 0.9 gets the authored preferred score. Every other case, the weights,
   filters, treatment and cooldowns are stock. The ranges still overlap (a top-level low-guts patient 0.75, a level-0
   near-revival one 0.7).
]]

local MPGate = require 'lib.mp_gate'

local V975 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v975'))
local _installed = false
local _c = { ratings = 0, preferred = 0, mp = 0, faults = 0, wrapped = 0, delivered = 0 }
V975.counters = _c
V975._cell_active = false
V975.THRESHOLD = 0.9

-- alias -> { step, steps, pins }: the stock file only (ACE's override of the alias has the corrected constant)
V975.FACTORIES = {
   { alias = 'stonehearth:actions:health:heal_entity', step = 1, pins = {
        { 'stonehearth/ai/actions/health/heal_entity_action.lua', 34, 68, '9ed192e9:1215', steps = 6 } } },
}

local function _pin_of(fn, pins)
   if type(fn) ~= 'function' then return nil, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   for _, p in ipairs(pins) do
      if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return p end
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- the authored preferred score for a hearthling at or above the guts share, nil otherwise
function V975.preferred_score(target)
   local species = radiant.entities.get_entity_data(target, 'stonehearth:species', false)
   if not (species and species.id == 'hearthling') then return nil end
   local resources = target:get_component('stonehearth:expendable_resources')
   local max = resources and resources:get_max_value('guts')
   if type(max) ~= 'number' or max <= 0 then return nil end
   if resources:get_value('guts') / max < V975.THRESHOLD then return nil end
   local level_score = 0
   local job_component = target:get_component('stonehearth:job')
   if job_component then
      level_score = job_component:get_normalized_level_score()
   end
   return 0.7 + level_score * 0.3
end

function V975._wrap(orig)
   return function(target, ...)
      local score = orig(target, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return score
      end
      _c.ratings = _c.ratings + 1
      local ok, s = pcall(V975.preferred_score, target)
      if not ok then
         _c.faults = _c.faults + 1
         return score
      end
      if s and s ~= score then
         _c.preferred = _c.preferred + 1
         if not V975._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V975 DELIVERED #1 a healer rated a patient close to revival with the preferred score') end)
         end
         return s
      end
      return score
   end
end

-- one factory's patient-search activity, checked without changing anything
function V975._check_factory(spec, f)
   assert(type(f) == 'table' and type(rawget(f, '_activity_sequence')) == 'table', spec.alias .. ' is not a compound factory')
   assert(rawget(f, '_aoc_v975') == nil, spec.alias .. ' already patched')
   local seq = rawget(f, '_activity_sequence')
   local a = seq[spec.step]
   assert(a and a.name == 'stonehearth:find_best_reachable_entity_by_type' and type(a.args) == 'table'
      and a.args.description == 'find healable entity', spec.alias .. ' step ' .. spec.step .. ' is not the patient search')
   local pin, why = _pin_of(a.args.rating_fn, spec.pins)
   assert(pin, spec.alias .. ' rating_fn is not a pinned body: ' .. tostring(why))
   assert(#seq == pin.steps, spec.alias .. ' has ' .. #seq .. ' steps')
   return a
end

-- every factory is checked first, then all are wrapped
function V975._install(load)
   assert(rawget(_G, 'stonehearth_ace') == nil, 'ACE present: its own ratings compare the guts share with 0.9')
   local todo = {}
   for _, spec in ipairs(V975.FACTORIES) do
      local f = load(spec.alias)
      todo[#todo + 1] = { f = f, a = V975._check_factory(spec, f) }
   end
   for _, t in ipairs(todo) do
      rawset(t.f, '_aoc_v975', true)
      t.a.args.rating_fn = V975._wrap(t.a.args.rating_fn)
      _c.wrapped = _c.wrapped + 1
   end
end

function V975.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v975_fix', true) == false then
      log:always('PATCH v975_fix SKIPPED (kill switch mods.aoc.v975_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') ~= nil then
      log:always('PATCH v975_fix SKIPPED (ACE 0.9.6.22 compares the guts share with 0.9 itself; only the game without ACE needs the fix)')
      return
   end
   local ok, err = pcall(V975._install, function(alias) return radiant.mods.load_script(alias) end)
   if ok then pcall(function() require('lib.perf_counters').register('v975', _c) end) end
   log:always('PATCH v975_fix %s', ok and string.format('INSTALLED (a healer prefers a patient close to revival again; %d patient searches)', _c.wrapped)
      or ('SKIPPED err=' .. tostring(err)))
end

return V975
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7d45256a
