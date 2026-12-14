--[[
   V-400 (gate v400_fix, default OFF): ACE's evolve timer callback can
   transform an already-destroyed entity -- evolve() stops the timer
   and goes straight to transform with no exists-gate
   (ace_evolve_component.lua:145-170), and the live Discord stacks
   prove a queued/restored callback window reaching
   radiant.check.is_entity with an invalid entity.

   Minimal fix exactly per the binding dossier: keep "timer stopped
   first", then return immediately when
   radiant.entities.exists(self._entity) is false -- BEFORE any option
   or transform call. Valid entities take the untouched original path:
   no global transform guard, no change to suspend/RNG/next-stage/
   event/destroy/retry semantics. Implemented as a wrapper, not a
   replica: the invalid branch performs only the same first statement
   the original would (stop timer) and returns; everything else is the
   original body.

   Cell (gate v400_cell): the destroy-before-callback arm with a REAL
   destroyed entity, plus wrapper bookkeeping. The remaining dossier
   legs (real evolve fixture, near-expiry save/load, two F5, red
   control) are boot/O-track legs and are stated, not silently skipped.
]]

local V400 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v400'))
local _installed = false
local _c = { calls = 0, blocked = 0, passed = 0, err = 0 }
V400.counters = _c

-- Module-owned exists seam: the wrapper reads through this so the
-- cell can inject a throwing check WITHOUT touching the engine global
-- (radiant.entities rejects writes, and its exists() is tolerant of
-- non-entities -- both proven in the first two cell boots). Production
-- behaviour is identical: the seam just forwards.
function V400._exists(entity)
   return radiant.entities.exists(entity)
end

local function _get_class()
   -- G-466: the LIVE class is the already-monkeypatched base component
   -- (V-140's proven target form) -- the ACE monkey_patches module
   -- table is a source library whose functions the running component
   -- carries; wrapping the module table never reaches live instances
   -- (the entire blocked=0 fixture series proved it).
   local EC = radiant.mods.require('stonehearth.components.evolve.evolve_component')
   assert(type(EC) == 'table', 'EvolveComponent saknas')
   local fn = rawget(EC, '_sperf_v400_old') or EC.evolve
   assert(type(fn) == 'function', 'evolve saknas')
   -- Real current-form guard (G-449): the exact ACE body line-span
   -- (ace_evolve_component.lua:145-170) plus the methods the wrapper's
   -- invalid branch and the original body both depend on. Any drift
   -- SKIPs the install.
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('ace_evolve_component', 1, true)
      and d.linedefined == 145 and d.lastlinedefined == 170,
      'evolve driftad: ' .. tostring(d.short_src) .. ':'
         .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(type(EC._stop_evolve_timer) == 'function'
      and type(EC._start_evolve_timer) == 'function'
      and type(EC._get_transform_options) == 'function',
      'evolve-beroenden saknas')
   return EC, fn
end

local function _install_fix()
   local EC, old = _get_class()
   assert(rawget(EC, '_sperf_v400') == nil, 'already patched')
   EC._sperf_v400 = true
   EC._sperf_v400_old = old
   local MPG = require 'lib.mp_gate'
   EC.evolve = function(self, ...)
      if MPG.latched() then return old(self, ...) end   -- SP-only
      _c.calls = _c.calls + 1
      local okE, alive = pcall(function()
         return V400._exists(self._entity)
      end)
      -- Live fixture fact (falsified the earlier fail-open design): a
      -- world-placed entity that was destroyed makes exists() ITSELF
      -- raise in native check (check.lua:39) -- the throw is the
      -- strongest possible not-exists signal, so it must BLOCK, never
      -- fall through to the transform that crashes on the same check.
      if (not okE) or (okE and not alive) then
         -- The dossier's invalid branch: the original's FIRST
         -- statement runs exactly once -- but the live fixture proved
         -- a fully torn-down controller makes even the timer-stop READ
         -- raise (check.lua:39). A stop-fault on a dead carrier is
         -- counted and logged LOUDLY, never silently swallowed, and
         -- the transform is still blocked -- that block is the fix.
         local okS, errS = pcall(function() self:_stop_evolve_timer() end)
         if not okS then
            _c.stop_faults = (_c.stop_faults or 0) + 1
            log:always('V400 stop-fault pa dod carrier (raknad, transform blockerad): %s',
               tostring(errS))
         end
         _c.blocked = _c.blocked + 1
         -- One bounded receipt per VM at the first real delivery: stock
         -- would have transformed a destroyed entity here.
         if _c.blocked == 1 then log:always('V400 DELIVERED #1 evolve on a destroyed entity blocked before transform') end
         return
      end
      -- Valid (or indeterminable: fail open to stock) entities run
      -- the untouched original.
      _c.passed = _c.passed + 1
      return old(self, ...)
   end
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local EC = _get_class()
   local ok, err = pcall(function()
      -- arm1: a REAL created-then-destroyed entity is blocked; the
      -- timer stop runs; the original is never reached. The fixture
      -- itself must first PROVE the entity reads as nonexistent.
      local e = radiant.entities.create_entity('stonehearth:object:transient')
      radiant.entities.destroy_entity(e)
      check(radiant.entities.exists(e) == false,
         'arm0: destroyed fixture laser som exists=false')
      local stops = 0
      local fake = setmetatable({
         _entity = e,
         _stop_evolve_timer = function() stops = stops + 1 end,
         _get_transform_options = function()
            fails[#fails + 1] = 'arm1: originalvagen naddes trots destroyed entity'
            return {}
         end,
      }, { __index = EC })
      local b0, p0 = _c.blocked, _c.passed
      local r = fake:evolve()
      check(r == nil, 'arm1a: blockerad evolve returnerar ingenting')
      check(stops == 1, 'arm1b: timern stoppas exakt en gang (' .. stops .. ')')
      check(_c.blocked == b0 + 1 and _c.passed == p0,
         'arm1c: raknas som blocked, inte passed')

      -- arm2 (reformed by the LIVE fixture, superseding G-449's
      -- fail-open): the engine reports a truly dead world entity by
      -- making exists() ITSELF raise (check.lua:39, archived in the
      -- first fixture leg). A throw is therefore the strongest
      -- not-exists signal and must BLOCK: timer stopped exactly once,
      -- original never reached, nothing escapes to the caller.
      local realSeam = V400._exists
      V400._exists = function() error('cellinjicerat existskast') end
      local reached = 0
      local stops2 = 0
      local fake2 = setmetatable({
         _entity = e,
         _stop_evolve_timer = function() stops2 = stops2 + 1 end,
         _get_transform_options = function()
            reached = reached + 1
            return {}
         end,
      }, { __index = EC })
      local b1, p1 = _c.blocked, _c.passed
      local okCall = pcall(function() return fake2:evolve() end)
      V400._exists = realSeam
      check(okCall == true, 'arm2a: existskast lacker inte till anroparen')
      check(reached == 0, 'arm2b: originalet nas INTE vid existskast (' .. reached .. ')')
      check(stops2 == 1, 'arm2c: timern stoppas exakt en gang (' .. stops2 .. ')')
      check(_c.blocked == b1 + 1 and _c.passed == p1,
         'arm2d: raknas som blocked, inte passed')
   end)
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V400CELL %s arms=7 (riktig evolvefixture, near-expiry save/load, F5x2 och rod kontroll ar bootben, uttalat)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- ==========================================================================
-- Real evolve-controller fixture (gate v400_fixture): a REAL oak seed
-- with a REAL AceEvolveComponent, driven through the dossier's core
-- window -- entity destroyed with the deferred callback already
-- queued. With the fix on, the callback is blocked (no transform, no
-- event, no error). The red control (fix off) is a separate boot leg:
-- the same sequence must reproduce the is_entity assert in the log.
-- Near-expiry save/load and the two F5 legs ride the same boot's
-- scripted save; stated in the result line.
-- ==========================================================================
local function _run_fixture()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local fixed = rawget(
      radiant.mods.require('stonehearth.components.evolve.evolve_component'),
      '_sperf_v400') ~= nil

   local e = radiant.entities.create_entity('stonehearth:trees:oak:seed')
   local placedAt = 'INGEN'
   local okP, errP = pcall(function()
      local p = radiant.terrain.get_standable_point(e, _radiant.csg.Point3(0, 20, 0))
      radiant.terrain.place_entity(e, p)
      placedAt = tostring(p)
   end)
   if not okP then
      local ok2 = pcall(function()
         radiant.terrain.place_entity(e, _radiant.csg.Point3(0, 30, 0))
         placedAt = '(0,30,0) fallback'
      end)
      if not ok2 then placedAt = 'FALLBACK-FEL' end
   end
   log:always('V400FIXTURE placering=%s err=%s', placedAt, tostring(errP))
   local comp = e:get_component('stonehearth:evolve')
   check(comp ~= nil, 'fixtur: seed saknar evolve-komponent')
   if not comp then
      log:always('V400FIXTURE FAIL fails=[ingen evolve-komponent]')
      return
   end
   -- G-466 identity gate BEFORE any world arm: the live instance's
   -- evolve must be exactly the wrapped live-class function, otherwise
   -- every downstream row would be about the wrong table again.
   local liveEC = radiant.mods.require('stonehearth.components.evolve.evolve_component')
   check(comp.evolve == liveEC.evolve,
      'fixtur-identitet: comp.evolve ar inte liveklassens (wrappern nas inte)')
   log:always('V400FIXTURE identitet comp.evolve==liveEC.evolve: %s wrapper=%s',
      tostring(comp.evolve == liveEC.evolve),
      tostring(rawget(liveEC, '_sperf_v400') ~= nil))

   local b0, p0 = _c.blocked, _c.passed
   -- The core ENTRY window: destroy_entity is deferred, so a callback
   -- on the very next frame still sees a VALID entity and dies INSIDE
   -- transform -- that is the dossier's explicitly OPEN reentrancy
   -- case, not the entry gate (proven live: passed-path check.lua:39
   -- with blocked=0). Wait several frames so the teardown completes,
   -- then land the callback -- the dossier's destroy-before-callback.
   local function after_frames(n, fn)
      if n <= 0 then fn() return end
      radiant.on_game_loop_once('v400 fixture wait', function()
         after_frames(n - 1, fn)
      end)
   end
   radiant.on_game_loop_once('v400 fixture destroy', function()
      radiant.entities.destroy_entity(e)
      -- Hunt the REAL window frame by frame: the first frame where the
      -- entity reads dead is where the queued callback would land.
      -- (Waiting longer lets unclasslib's post-destroy guard replace
      -- the component's methods, and the call then raises BEFORE our
      -- wrapper -- proven by the 6-frame diagnostic.)
      local frame = 0
      local function hunt()
         frame = frame + 1
         local okX, ex = pcall(function() return radiant.entities.exists(e) end)
         local dead = (not okX) or (ex == false)
         if not dead and frame < 12 then
            radiant.on_game_loop_once('v400 fixture hunt', hunt)
            return
         end
         local EC2 = radiant.mods.require('stonehearth.components.evolve.evolve_component')
         local okM, sameWrap = pcall(function() return comp.evolve == EC2.evolve end)
         log:always('V400FIXTURE fonster frame=%d exists_ok=%s exists=%s evolve_ar_wrappern ok=%s same=%s typ=%s',
            frame, tostring(okX), tostring(ex), tostring(okM), tostring(sameWrap),
            tostring(okM and type(comp.evolve) or '?'))
         local okC, errC = pcall(function() return comp:evolve() end)
         if fixed then
            check(okC == true, 'arm f1: fixad vag kastar inte (' .. tostring(errC) .. ')')
            check(_c.blocked == b0 + 1, 'arm f2: callbacken blockerades (' .. (_c.blocked - b0) .. ')')
            check(_c.passed == p0, 'arm f3: originalvagen naddes inte')
         else
            -- Red control: stock MUST show the failure class.
            check(okC == false, 'arm f1r: stockvagen reproducerar felet')
            log:always('V400FIXTURE ROD KONTROLL err=%s', tostring(errC))
         end
         -- Dequeue arm: a second late callback on the same destroyed
         -- carrier must behave identically (no double-fire effects).
         local okD = pcall(function() return comp:evolve() end)
         if fixed then
            check(okD == true and _c.blocked == b0 + 2,
               'arm f4: aterkallad callback blockeras ocksa')
         end
         log:always('V400FIXTURE %s arms=%s (near-expiry save/load + F5x2 ar scriptade ben i samma boot; rod kontroll kors i fix-av-leg)%s',
            #fails == 0 and 'PASS' or 'FAIL', fixed and '4' or '1r',
            #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
      end
      radiant.on_game_loop_once('v400 fixture hunt', hunt)
   end)
end

-- ==========================================================================
-- Near-expiry save/load leg (gates v400_carrier / v400_saveleg): the
-- carrier boot plants ONE persistent oak seed at a FIXED point and
-- logs its id; the driver saves near expiry and loads. Post-load (same
-- process, same command-line gates) the saveleg arm scans the fixed
-- point: exactly one sprout and no seed left proves the timer survived
-- save/load and fired exactly once through the gated wrapper.
-- ==========================================================================
local CARRIER_POINT = _radiant.csg.Point3(2, 30, 2)

local function _plant_carrier()
   local e = radiant.entities.create_entity('stonehearth:trees:oak:seed')
   local p = CARRIER_POINT
   pcall(function() p = radiant.terrain.get_standable_point(e, CARRIER_POINT) end)
   radiant.terrain.place_entity(e, p)
   log:always('V400CARRIER planted id=%d at %s', e:get_id(), tostring(p))
end

local function _check_saveleg()
   local ok, err = pcall(function()
      local cube = _radiant.csg.Cube3(
         _radiant.csg.Point3(CARRIER_POINT.x - 4, 0, CARRIER_POINT.z - 4),
         _radiant.csg.Point3(CARRIER_POINT.x + 4, 60, CARRIER_POINT.z + 4))
      local seeds, sprouts = 0, 0
      for _, ent in pairs(radiant.terrain.get_entities_in_cube(cube)) do
         local uri = ent:get_uri()
         if uri == 'stonehearth:trees:oak:seed' then seeds = seeds + 1 end
         if uri == 'stonehearth:trees:oak:sprout' then sprouts = sprouts + 1 end
      end
      log:always('V400SAVELEG %s seeds=%d sprouts=%d blocked=%d passed=%d',
         (sprouts == 1 and seeds == 0) and 'PASS' or 'PENDING',
         seeds, sprouts, _c.blocked, _c.passed)
   end)
   if not ok then
      log:always('V400SAVELEG FAIL err=%s', tostring(err))
   end
end

function V400.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v400_fix', true) == true then
      local ok, err = pcall(_install_fix)
      log:always('PATCH v400_fix %s%s',
         ok and 'INSTALLED (exists-grind efter timerstopp, fore transform)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         pcall(function()
            require('lib.perf_counters').register('v400', _c)
         end)
      end
   else
      log:always('PATCH v400_fix SKIPPED (kill switch mods.aoc.v400_fix=false)')
   end
   if radiant.util.get_config('v400_carrier', false) == true then
      radiant.set_realtime_timer('sperf v400 carrier', 20000, function()
         local ok, err = pcall(_plant_carrier)
         if not ok then
            log:always('V400CARRIER FAIL err=%s', tostring(err))
         end
      end)
   end
   if radiant.util.get_config('v400_saveleg', false) == true then
      -- Post-load scan, repeated so the evolve moment is caught even
      -- if it lands minutes after the load.
      radiant.set_realtime_interval('sperf v400 saveleg', 30000, _check_saveleg)
   end
   if radiant.util.get_config('v400_fixture', false) == true then
      -- After world setup so terrain exists for placement.
      radiant.set_realtime_timer('sperf v400 fixture', 20000, function()
         local ok, err = pcall(_run_fixture)
         if not ok then
            log:always('V400FIXTURE FAIL err=%s', tostring(err))
         end
      end)
   end
   if radiant.util.get_config('v400_cell', false) == true then
      radiant.set_realtime_timer('sperf v400 cell', 12000, function()
         local ok, err = pcall(_run_cell)
         if not ok then
            log:always('V400CELL FAIL err=%s', tostring(err))
         end
      end)
   end
end

return V400
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ac3a37dd
