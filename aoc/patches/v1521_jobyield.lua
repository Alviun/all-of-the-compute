--[[
   V-1521: a building plan job misses its yields when the host's microsecond clock wraps (gate v1521_fix, default on;
   kill switch mods.aoc.v1521_fix=false; server, MPGate first; stock radiant, ACE not required).

   PersistentJob:maybe_yield (radiant/controllers/persistent_job.lua:71-76) yields once WORK_QUANTUM (1000 us) has passed
   since _last_yield, measured as _host:get_realtime_us() - _last_yield. That clock is the low 32 bits of the host's
   microsecond counter and wraps every 2^32 us (71.6 minutes, the clock of V-1197). A job whose last yield lies before a
   wrap and whose next check lies after it sees a negative difference and never yields again until the clock has passed
   the old stamp, so the rest of the job (a plan, its blueprints, pieces and dependencies) runs in one server step.
   Codex G-1417: 40 blueprint parts give 10 yields normally and 0 across the wrap.

   Fix: when the clock reads below the stored stamp, the elapsed time is taken modulo 2^32, so the job yields on the
   same quantum as before the wrap. Every other case is the stock body. The five building jobs (ComputePlanJob,
   BlueprintJob, BlueprintsToBuildingPiecesJob, BuildingPieceDependenciesJob, PersistentJobSequence) inherit the method
   through unclasslib, whose wrapper calls origin[k] on the class the method came from at every call
   (unclasslib.lua:397-401); that class is read from a live job class's __from table and patched there.
]]

local MPGate = require 'lib.mp_gate'

local V1521 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1521'))
local _installed = false
local _c = { wrapped = 0, yields = 0, mp = 0, faults = 0, delivered = 0 }
V1521.counters = _c
V1521._cell_active = false

local WRAP = 4294967296
local SRC = 'radiant/controllers/persistent_job.lua'
local PIN = { 71, 76 }
local JOBS = {
   'stonehearth.components.building2.plan.jobs.plan_job',
   'stonehearth.components.building2.plan.jobs.blueprint_job',
   'stonehearth.components.building2.plan.jobs.blueprints_to_building_pieces_job',
   'stonehearth.components.building2.plan.jobs.building_piece_dependencies_job',
   'stonehearth.lib.persistent_job_sequence',
}

local function _shape(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if src:sub(-#SRC) == SRC and d.linedefined == PIN[1] and d.lastlinedefined == PIN[2] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

local function _receipt(what, ...)
   local msg = string.format(what, ...)
   if V1521._cell_active then
      pcall(function() log:always('V1521 CELL %s', msg) end)
   elseif _c.delivered == 0 then
      _c.delivered = 1
      pcall(function() log:always('V1521 DELIVERED #1 %s', msg) end)
   end
end

-- What the call does: 'stock' (the stock body, which yields itself when due), 'yield' (the clock is below the stamp and
-- a quantum has passed modulo 2^32) or 'wait'. Decided under pcall; the yield itself happens outside it, since Lua 5.1
-- cannot yield across pcall. self is the job's PersistentJob part (unclasslib's base object); self._this is the job.
function V1521._decide(quantum, self)
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      return 'stock'
   end
   local last = self._this._sv._last_yield
   local now = _host:get_realtime_us()
   if type(last) ~= 'number' or type(now) ~= 'number' or now >= last then
      return 'stock'
   end
   _c.wrapped = _c.wrapped + 1
   if (now - last) % WRAP >= quantum then
      _c.yields = _c.yields + 1
      _receipt('a building job yielded across the microsecond clock wrap (stamp %d, clock %d)', last, now)
      return 'yield'
   end
   return 'wait'
end

function V1521._install(PJ)
   assert(type(PJ) == 'table', 'PersistentJob class missing')
   if rawget(PJ, '_aoc_v1521') then return end
   local orig = rawget(PJ, 'maybe_yield')
   local ok, why = _shape(orig)
   assert(ok, 'maybe_yield is not the pinned stock body: ' .. tostring(why))
   local quantum = rawget(PJ, 'WORK_QUANTUM')
   assert(type(quantum) == 'number' and quantum > 0, 'WORK_QUANTUM missing')
   rawset(PJ, '_aoc_v1521', true)
   rawset(PJ, '_aoc_v1521_old', orig)
   rawset(PJ, 'maybe_yield', function(self)
      local okc, act = pcall(V1521._decide, quantum, self)
      if not okc then
         _c.faults = _c.faults + 1
         if _c.faults == 1 then pcall(function() log:always('V1521 fault, stock maybe_yield used: %s', tostring(act)) end) end
         act = 'stock'
      end
      if act == 'stock' then
         return orig(self)
      end
      if act == 'yield' then
         -- the stock body's two lines (persistent_job.lua:73-74)
         self:yield()
         self._this._sv._last_yield = _host:get_realtime_us()
      end
   end)
end

-- the class each live job inherits maybe_yield from; all five must name one and the same class
function V1521._origins(require_fn)
   local origin, n = nil, 0
   for _, path in ipairs(JOBS) do
      local C = require_fn(path)
      assert(type(C) == 'table', path .. ' missing')
      local from = rawget(C, '__from')
      local f = type(from) == 'table' and from.maybe_yield or nil
      assert(type(f) == 'table' and type(f.class) == 'table', path .. ' does not inherit maybe_yield')
      assert(rawget(C, 'maybe_yield') == nil or rawget(rawget(C, '__inherited') or {}, 'maybe_yield') == rawget(C, 'maybe_yield'),
         path .. ' redefines maybe_yield')
      assert(origin == nil or rawequal(origin, f.class), path .. ' inherits maybe_yield from another class')
      origin = f.class
      n = n + 1
   end
   return origin, n
end

function V1521.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1521_fix', true) == false then
      log:always('PATCH v1521_fix SKIPPED (kill switch mods.aoc.v1521_fix=false)')
      return
   end
   if radiant.util.get_config('v1521_cell_book', false) == true then V1521._cell_active = true end
   local ok, err = pcall(function()
      local origin = V1521._origins(function(p) return radiant.mods.require(p) end)
      V1521._install(origin)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1521', _c) end) end
   log:always('PATCH v1521_fix %s', ok and 'INSTALLED (a building job keeps yielding across the microsecond clock wrap)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V1521
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 936e8ff0
