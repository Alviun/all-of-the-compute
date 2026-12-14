--[[
   V-420 (gate v420_fix, DEFAULT OFF -- G-806: construction and cells only, no
   native/default verdict yet; sub-gate v420_preemption default true under the
   master; SP-only via lib.mp_gate).

   Stock CompoundActionFactory:__init (services/server/ai/compound_action_factory.lua:29-42)
   copies does/args/think_output/weight/scheduler_priority/priority from the
   action class but never `disable_preemption`. instantiate_action (:68-75)
   still forwards `self._disable_preemption`, so the AI service
   (ai_service.lua:425-432) always receives nil -> false: the ExecutionFrame
   flag of a compound is never set. Vanilla/ACE HumanSimpleLaborDispatcher
   declares disable_preemption=true.

   No sunk-cost arm (G-1148, 2026-10-13): the native node is built from the
   factory's `_base_action`, and its inner LuaAction reads the base class's
   inherited sunk_cost_boost through lua_gettable, so ACE's
   HumanWorkDispatcher 0.15 already reaches the scheduler in stock (nil falls
   back to the configured 0.05, not zero). Copying the field to the factory
   restored nothing; that arm and its sub-gate are removed.

   Form (research/V420_COMPOUND_POLICY_SOURCE_CLOSURE_2026-08-28.md, G-806):
   source-guarded wrap of __init that calls the original exactly once and
   raw-copies `disable_preemption -> _disable_preemption` (nil/false preserved
   distinctly, only into a nil destination); plus a one-time repair of the
   already loaded first-party simple-labor dispatcher factory (its alias), only
   when the factory field is nil, the base action declares the field and the
   base action's source is the first-party dispatcher file. Foreign/non-nil
   owners and the TaskGroup path untouched. A repaired Lua field is NOT a
   repaired native node: the first real instantiate_action after the repair is
   what binds the native consumer (row `V420 BOUND`, the only DELIVERED site).
]]

local V420 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v420'))
local _installed = false
local _c = { future = 0, repaired = 0, preempt_set = 0, bound = 0, skipped_foreign = 0, skipped_unknown = 0, restored = 0, err = 0 }
V420.counters = _c
V420._gates = { preemption = true }
-- Every factory this module touched (strong): the MP latch restores exactly
-- the fields it set before the stock consumer reads them again.
local _touched_list = {}
V420._touched_list = _touched_list
-- Pinned stock spans (compound_action_factory.lua); verified offline against the
-- real class file by tools/tests/v420_pins.test.lua.
V420._PINS = { init = { 29, 42 }, inst = { 68, 76 } }

local function pack(...) return { n = select('#', ...), ... } end

local ALIASES = {
   { alias = 'stonehearth:actions:dispatcher:human_simple_labor', does = 'stonehearth:work' },
}
local FIRST_PARTY = { 'stonehearth/ai/actions/dispatchers/human_', 'stonehearth_ace/ai/actions/dispatchers/human_' }

local function _src_of(fn)
   if type(fn) ~= 'function' then return '' end
   local ok, d = pcall(debug.getinfo, fn, 'S')
   if not ok or type(d) ~= 'table' then return '' end
   return tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
end

local function _first_party_class(cls)
   if type(cls) ~= 'table' then return false end
   local src = _src_of(cls.compose_utility)
   for _, p in ipairs(FIRST_PARTY) do
      if src:find(p, 1, true) then return true end
   end
   return false
end
V420._first_party_class = _first_party_class

-- Future ctors (G-807/G-808): a class is first-party only when EVERY function
-- it carries comes from the stonehearth or stonehearth_ace trees (a borrowed
-- stock method on a foreign class is not enough) AND the chunk constructing
-- the factory -- the action file calling ai:create_compound_action -- is
-- first-party itself. A class without any function cannot be attributed and
-- is left alone.
local function _first_party_src(src)
   return src:find('stonehearth/', 1, true) == 1 or src:find('stonehearth_ace/', 1, true) == 1
      or src:find('/stonehearth/', 1, true) ~= nil or src:find('/stonehearth_ace/', 1, true) ~= nil
end
local function _first_party_all(cls)
   if type(cls) ~= 'table' then return false end
   local n = 0
   for _, v in pairs(cls) do
      if type(v) == 'function' then
         n = n + 1
         if not _first_party_src(_src_of(v)) then return false end
      end
   end
   return n > 0
end
-- The constructing chunk: the first stack frame that is neither the class
-- library, radiant, this mod nor native.
local function _caller_first_party()
   for level = 2, 12 do
      local ok, d = pcall(debug.getinfo, level, 'S')
      if not ok or d == nil then return false end
      local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
      if src ~= '' and src ~= '[c]' and not src:find('unclasslib', 1, true) and not src:find('radiant/', 1, true)
            and not src:find('aoc/', 1, true) then
         return _first_party_src(src)
      end
   end
   return false
end
local function _future_guard(cls)
   return _first_party_all(cls) and _caller_first_party()
end
V420._first_party_all = _first_party_all
V420._caller_first_party = _caller_first_party
V420._future_guard = _future_guard

-- Known declarations (G-808): the current stock/ACE corpus declares exactly
-- this policy; a copy happens only for a known class identity with the
-- declared value. Everything else is an unknown policy owner -> stock. (ACE's
-- human work dispatcher sunk_cost_boost=0.15 already reaches the native node
-- through _base_action: G-1148.)
local KNOWN = {
   ['human simple labor dispatcher|stonehearth:work'] = { disable_preemption = true },
}
local function _known_policy(cls)
   if type(cls) ~= 'table' then return nil end
   local decl = KNOWN[tostring(cls.name) .. '|' .. tostring(cls.does)]
   if decl == nil then return nil end
   for k, v in pairs(decl) do
      if cls[k] ~= v then return nil end
   end
   return decl
end
V420._known_policy = _known_policy
-- Seam (real by default; the cells inject fakes for their synthetic classes and
-- test the real guards directly).
V420._deps = { first_party_future = _future_guard, known_policy = _known_policy }

-- Owner-exact MP-latch restoration: exactly the fields this module set, only
-- while they still hold the value it set. `list` defaults to every touched factory.
function V420._restore_for_latch(list)
   local n = 0
   for _, f in ipairs(list or _touched_list) do
      local t = rawget(f, '_aoc_v420_touched')
      if t ~= nil then
         if t.p_set and rawget(f, '_disable_preemption') == t.p then f._disable_preemption = nil end
         f._aoc_v420_touched = nil
         n = n + 1
      end
   end
   if list == nil then for i = #_touched_list, 1, -1 do _touched_list[i] = nil end end
   _c.restored = _c.restored + n
   return n
end

-- Raw copy into a nil destination only, and only the field of a KNOWN
-- declaration; false would be copied as declared.
local function _apply(factory, cls, kind)
   local gates = V420._gates
   local decl = V420._deps.known_policy(cls)
   if decl == nil then
      _c.skipped_unknown = _c.skipped_unknown + 1
      return false
   end
   local set_p = false
   if gates.preemption and decl.disable_preemption ~= nil and rawget(factory, '_disable_preemption') == nil and cls.disable_preemption ~= nil then
      factory._disable_preemption = cls.disable_preemption
      _c.preempt_set = _c.preempt_set + 1
      set_p = true
   end
   if set_p then
      if kind == 'future' then _c.future = _c.future + 1 else _c.repaired = _c.repaired + 1 end
      local t = rawget(factory, '_aoc_v420_touched') or { name = tostring(cls.name), kind = kind }
      t.p_set = true; t.p = cls.disable_preemption
      if rawget(factory, '_aoc_v420_touched') == nil then _touched_list[#_touched_list + 1] = factory end
      factory._aoc_v420_touched = t
   end
   return set_p
end
V420._apply = _apply

local function _install()
   local CAF = radiant.mods.require('stonehearth.services.server.ai.compound_action_factory')
   assert(type(CAF) == 'table', 'CompoundActionFactory missing')
   assert(rawget(CAF, '_aoc_v420') == nil, 'already patched')
   -- unclasslib's class() keeps the user constructor in __user_init
   -- (unclasslib.lua:85, like destroy -> __user_destroy); class_mt.__init calls it.
   local slot = (type(rawget(CAF, '__user_init')) == 'function') and '__user_init' or '__init'
   local old = rawget(CAF, slot)
   assert(type(old) == 'function', slot .. ' missing')
   local P = V420._PINS
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('compound_action_factory', 1, true) and d.linedefined == P.init[1] and d.lastlinedefined == P.init[2],
      slot .. ' is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local old_inst = rawget(CAF, 'instantiate_action')
   assert(type(old_inst) == 'function', 'instantiate_action missing')
   local di = debug.getinfo(old_inst, 'S')
   assert(di.short_src:find('compound_action_factory', 1, true) and di.linedefined == P.inst[1] and di.lastlinedefined == P.inst[2],
      'instantiate_action is not the stock body: ' .. tostring(di.short_src) .. ':' .. tostring(di.linedefined) .. '-' .. tostring(di.lastlinedefined))
   local MPG = require 'lib.mp_gate'
   CAF._aoc_v420 = true
   CAF._aoc_v420_old = old
   CAF._aoc_v420_old_inst = old_inst
   CAF._aoc_v420_slot = slot

   -- Stock first in MP; otherwise the original exactly once, then the copy for
   -- first-party classes only (G-807 future-foreign guard).
   CAF[slot] = function(self, action_class)
      if MPG.latched() then return old(self, action_class) end
      old(self, action_class)
      local okg, fp = pcall(V420._deps.first_party_future, action_class)
      if not okg or not fp then
         _c.skipped_foreign = _c.skipped_foreign + 1
         return
      end
      local ok, err = pcall(_apply, self, action_class, 'future')
      if not ok then _c.err = _c.err + 1; log:always('V420 apply err=%s', tostring(err)) end
   end

   -- Read-only: the first SUCCESSFUL real instantiation of a touched factory is
   -- the moment the native consumer received the restored fields; an error in
   -- the original propagates before any receipt (G-807).
   CAF.instantiate_action = function(self, ...)
      -- MP fallback (G-808): if the latch subscription never fired, restore this
      -- factory's owned fields before the native consumer reads them.
      if MPG.latched() and rawget(self, '_aoc_v420_touched') ~= nil then
         V420._restore_for_latch({ self })
      end
      local r = pack(old_inst(self, ...))
      local t = rawget(self, '_aoc_v420_touched')
      if t ~= nil and not rawget(self, '_aoc_v420_bound') and r.n >= 1 and r[1] ~= nil then
         self._aoc_v420_bound = true
         _c.bound = _c.bound + 1
         if not V420._in_cell then
            log:always('V420 BOUND %s (%s) disable_preemption=%s',
               t.name, t.kind, tostring(self._disable_preemption))
            if _c.bound == 1 then
               log:always('V420 DELIVERED #1 restored disable_preemption reached the native node on the first successful instantiation (%s)', t.name)
            end
         end
      end
      return unpack(r, 1, r.n)
   end

   -- Repair the two first-party dispatcher factories that already exist.
   if not MPG.latched() then
      for _, a in ipairs(ALIASES) do
         local okL, f = pcall(radiant.mods.load_script, a.alias)
         if okL and type(f) == 'table' and f.does == a.does and type(rawget(f, '_base_action')) == 'table' then
            if _first_party_class(f._base_action) then
               _apply(f, f._base_action, 'repair')
            else
               _c.skipped_foreign = _c.skipped_foreign + 1
            end
         else
            _c.skipped_foreign = _c.skipped_foreign + 1
         end
      end
   end
   -- A later MP latch restores every touched factory before the stock consumer reads it.
   pcall(function()
      MPG.subscribe('v420_fix', function()
         local n = V420._restore_for_latch()
         log:always('V420 MP latched: %d touched compound factories restored to stock fields', n)
      end)
   end)
end

function V420.row(tag)
   return string.format('V420 %s future=%d repaired=%d preempt_set=%d bound=%d skipped_foreign=%d skipped_unknown=%d restored=%d err=%d',
      tag, _c.future, _c.repaired, _c.preempt_set, _c.bound, _c.skipped_foreign, _c.skipped_unknown, _c.restored, _c.err)
end

-- Shared cell scaffolding: synthetic action classes through the installed
-- constructor; instantiate_action observed through a read-only stub of the
-- node creator (no native node is ever created by a cell).
local function _cell(kind, body)
   local CAF = radiant.mods.require('stonehearth.services.server.ai.compound_action_factory')
   assert(rawget(CAF, '_aoc_v420') == true, 'cell requires the fix installed')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local saved_gates, saved_deps = V420._gates, V420._deps
   local saved_node = stonehearth.ai.create_compound_action_node
   local function mk(fields)
      local cls = { does = 'aoc:v420:test', args = {}, priority = { 0, 1 }, name = 'v420 test ' .. kind }
      for k, v in pairs(fields or {}) do cls[k] = v end
      return cls
   end
   local captured = {}
   stonehearth.ai.create_compound_action_node = function(entity, route, ctor, seq, placeholders, parent, disable_preemption)
      captured[#captured + 1] = disable_preemption
      return { synthetic = true }
   end
   V420._gates = { preemption = true }
   -- Synthetic classes live in aoc source and carry test declarations: the seam
   -- treats every cell class as first-party except the one named 'foreign' and
   -- accepts its declared fields. The REAL guards are exercised by dedicated arms
   -- (A13-A15) through V420._future_guard / _known_policy.
   V420._deps = {
      first_party_future = function(cls) return cls.name ~= 'foreign' end,
      known_policy = function(cls)
         if cls.name == 'foreign' then return nil end
         local d = {}
         if cls.disable_preemption ~= nil then d.disable_preemption = cls.disable_preemption end
         return next(d) ~= nil and d or nil
      end,
   }
   local ok, err = pcall(body, CAF, mk, check, captured)
   stonehearth.ai.create_compound_action_node = saved_node
   V420._gates = saved_gates
   V420._deps = saved_deps
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   return fails
end

local function _run_cell_a()
   local fails = _cell('A', function(CAF, mk, check, captured)
      -- A1: declared true is copied.
      local fa = CAF(mk({ disable_preemption = true }))
      check(fa._disable_preemption == true and fa.sunk_cost_boost == nil, 'A1: disable_preemption=true kopieras, sunk forblir nil')
      -- A2/A3: false preserved; undeclared stays nil.
      local fc = CAF(mk({ disable_preemption = false }))
      local fd = CAF(mk())
      check(fc._disable_preemption == false, 'A2: false bevaras som deklarerat')
      check(fd._disable_preemption == nil, 'A3: odeklarerat forblir nil')
      -- A4: instantiate_action forwards the exact flag to the node creator.
      fa:instantiate_action({}, 'v420', nil); fc:instantiate_action({}, 'v420', nil); fd:instantiate_action({}, 'v420', nil)
      check(captured[1] == true and captured[2] == false and captured[3] == nil, 'A4: instantiate_action vidarebefordrar true/false/nil exakt')
      -- A5: the bound marker fires once per touched factory, never for untouched ones.
      check(fa._aoc_v420_bound == true and fc._aoc_v420_bound == true and fd._aoc_v420_bound == nil, 'A5: BOUND markeras en gang per rord fabrik')
      -- A6: the real simple-labor dispatcher carries its declared policy after the repair (Lua side only).
      local okS, simple = pcall(radiant.mods.load_script, 'stonehearth:actions:dispatcher:human_simple_labor')
      check(okS and type(simple) == 'table' and simple._disable_preemption == true and rawget(simple, '_aoc_v420_touched') ~= nil,
         'A6: simple-labor-dispatchern har disable_preemption=true (Lua-faltet; native binds vid nasta instansiering)')
      -- A7: a foreign-looking class is not repaired (cell classes carry aoc source).
      local sf0 = _c.skipped_foreign
      local fake = { does = 'stonehearth:work', _base_action = mk({ disable_preemption = true, compose_utility = function() end }) }
      if V420._first_party_class(fake._base_action) then V420._apply(fake, fake._base_action, 'repair') else _c.skipped_foreign = _c.skipped_foreign + 1 end
      check(_c.skipped_foreign == sf0 + 1 and fake._disable_preemption == nil, 'A7: frammande klass repareras inte')
      -- A8: sub-gate off leaves the field alone.
      V420._gates = { preemption = false }
      local fg = CAF(mk({ disable_preemption = true }))
      check(fg._disable_preemption == nil, 'A8: v420_preemption av -> faltet lamnas nil')
      -- A9 (control): the stock constructor drops the field.
      local fh = setmetatable({}, { __index = CAF })
      CAF._aoc_v420_old(fh, mk({ disable_preemption = true }))
      check(fh._disable_preemption == nil and fh.does == 'aoc:v420:test', 'A9: stockkonstruktorn tappar disable_preemption -- defekten')
      -- A10 (G-807): a future ctor of a foreign class is left alone.
      local sf1 = _c.skipped_foreign
      local ff = CAF(mk({ name = 'foreign', disable_preemption = true }))
      check(ff._disable_preemption == nil and rawget(ff, '_aoc_v420_touched') == nil and _c.skipped_foreign == sf1 + 1, 'A10: frammande framtida klass kopieras inte')
      -- A11 (G-807): no receipt when the original instantiate throws.
      local fx = CAF(mk({ disable_preemption = true }))
      stonehearth.ai.create_compound_action_node = function() error('injected node failure', 0) end
      local okx, errx = pcall(function() return fx:instantiate_action({}, 'v420', nil) end)
      check(okx == false and tostring(errx):find('injected node failure', 1, true) ~= nil and rawget(fx, '_aoc_v420_bound') == nil,
         'A11: kastande instantiate -> felet propagerar, ingen BOUND/receipt')
      -- A12 (G-807): the MP latch restores exactly the fields this module set (cell list only).
      V420._gates = { preemption = true }
      local fy = CAF(mk({ disable_preemption = true }))
      local fz = CAF(mk({ disable_preemption = false }))
      fz._disable_preemption = true   -- changed by someone else after the copy: not ours to restore
      local r0 = _c.restored
      local n = V420._restore_for_latch({ fy, fz })
      check(n == 2 and fy._disable_preemption == nil and fz._disable_preemption == true and rawget(fy, '_aoc_v420_touched') == nil
         and _c.restored == r0 + 2, 'A12: MP-latch aterstaller exakt agda falt (frammande varde lamnas)')
      -- A13-A15 (G-808): the REAL guards, not the seam. A cell class lives in aoc
      -- source and is constructed here -> rejected; the real simple-labor base
      -- action is a known declaration; a borrowed stock method on a foreign
      -- declaration is unknown.
      local okS2, simple2 = pcall(radiant.mods.load_script, 'stonehearth:actions:dispatcher:human_simple_labor')
      local base = okS2 and type(simple2) == 'table' and rawget(simple2, '_base_action') or nil
      check(V420._future_guard(mk({ disable_preemption = true })) == false and V420._caller_first_party() == false,
         'A13: riktiga guarden avvisar cellens egen klass (aoc-source, aoc-anropare)')
      check(base ~= nil and V420._first_party_all(base) == true and V420._known_policy(base) ~= nil and V420._known_policy(base).disable_preemption == true,
         'A14: riktiga simple-labor-klassen ar first-party med kand deklaration')
      local borrowed = { name = 'foreign policy', does = 'stonehearth:work', disable_preemption = true, compose_utility = base and base.compose_utility or nil }
      check(V420._known_policy(borrowed) == nil and V420._future_guard(borrowed) == false,
         'A15: frammande deklaration med lanad stockmetod ar okand och avvisas')
   end)
   log:always('V420CELLA %s arms=15%s', #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- Record (G-1148): sunk cost is not this module's to copy. The native node is built from the factory's _base_action
-- (compound_action_factory.lua:68-75), whose inherited sunk_cost_boost the inner LuaAction reads.
local function _run_cell_b()
   local fails = _cell('B', function(CAF, mk, check)
      -- B1: a declared sunk_cost_boost is not copied onto the factory; its _base_action carries the class value.
      local cls = mk({ sunk_cost_boost = 0.15 })
      local fb = CAF(cls)
      check(rawget(fb, 'sunk_cost_boost') == nil and rawget(fb, '_base_action') == cls and fb._base_action.sunk_cost_boost == 0.15
         and rawget(fb, '_aoc_v420_touched') == nil,
         'B1: sunk_cost_boost kopieras inte; _base_action bar klassens 0.15')
      -- B2: the real work dispatcher's base action carries 0.15 with ACE (vanilla declares none); its factory is untouched.
      local okW, work = pcall(radiant.mods.load_script, 'stonehearth:actions:dispatcher:human_work')
      local expect = (rawget(_G, 'stonehearth_ace') ~= nil) and 0.15 or nil
      local base = okW and type(work) == 'table' and rawget(work, '_base_action') or nil
      check(type(base) == 'table' and base.sunk_cost_boost == expect and rawget(work, 'sunk_cost_boost') == nil and rawget(work, '_aoc_v420_touched') == nil,
         'B2: work-dispatcherns _base_action har sunk_cost_boost=' .. tostring(expect) .. ', fabriken orord')
   end)
   log:always('V420CELLB %s arms=2%s', #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V420.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v420_fix', false) ~= true then
      log:always('PATCH v420_fix SKIPPED (default off: G-806 allows construction and cells only, no native/default verdict yet)')
      return
   end
   V420._gates = {
      preemption = radiant.util.get_config('v420_preemption', true) ~= false,
   }
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v420_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v420_fix INSTALLED (compound factories keep disable_preemption; no sunk-cost arm, G-1148; preemption=%s) %s',
      tostring(V420._gates.preemption), V420.row('INSTALL'))
   pcall(function() require('lib.perf_counters').register('v420', _c) end)
   local want_a = radiant.util.get_config('v420_cell_a', false)
   local want_b = radiant.util.get_config('v420_cell_b', false)
   if want_a == true or want_a == 'true' or want_b == true or want_b == 'true' then
      local fired = false
      local function arm()
         if fired then return end
         fired = true
         V420._in_cell = true
         if want_a == true or want_a == 'true' then
            local okc, errc = pcall(_run_cell_a)
            if not okc then log:always('V420CELLA FAIL err=%s', tostring(errc)) end
         end
         if want_b == true or want_b == 'true' then
            local okc, errc = pcall(_run_cell_b)
            if not okc then log:always('V420CELLB FAIL err=%s', tostring(errc)) end
         end
         V420._in_cell = false
      end
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
   end
end

return V420
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1611bfdf
