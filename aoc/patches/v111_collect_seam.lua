--[[
   V111COLLECT (gate v111_collect_fix, default on since 0.97.1; kill switch false --
   narrow task-seam fix for the dangling-closure crash (V-111), in the
   corrected G-645 p3/p4 form:

   * the token is dropped in the returned task instance's `_destroy`,
     the COMMON terminal every path passes -- public destroy
     (task.lua:39-46 calls self:_destroy()) AND the normal success path
     Task:__action_stopped (task.lua:363 calls self:_destroy()
     directly);
   * exact frozen body shapes are required for TaskGroup.create_task
     (task_group.lua:141-158) and Task._destroy (task.lua:48-61);
   * G-646 p6 terminal guarantee: an empty instance `_destroy` slot is
     class-wrapped; a callable foreign raw slot is COMPOSITION-wrapped
     (token false first, then exact delegation); a non-callable raw
     slot or nil task kills the token immediately (fail-closed) --
     the guarded rating never stays live without a terminal;
   * `_installed` commits only after a successful TXN (retry allowed).
     DEFAULT ON since 0.97.1: the craft cell (tools/cells/v111craft.ps1) shows a real carpenter crafting with the
     seam on (cells_fix_20261116_203909) and ACE's closure raising on a late call without it (cells_control_20261116_204213).

   Seam: wrapper on TaskGroup:create_task, active ONLY for
   'stonehearth:collect_ingredient' whose args.rating_fn IS ACE's
   line-42 closure (ace_collect_ingredients_orchestrator.lua:42). Args
   are copied; rating_fn is replaced via the module-level factory over
   token.alive: a dead token answers numeric 0 without touching the
   original closure; a live token delegates exactly.
]]

local TXN = require 'lib.txn_install'
local MPGate = require 'lib.mp_gate'

local V111C = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v111'))
local _installed = false

-- Frozen body shapes.
local TG_SHAPE = { src = 'task_group', from = 141, to = 158 }
local TD_SHAPE = { src = 'tasks/task.lua', from = 48, to = 61 }
local RATING_SRC = 'ace_collect_ingredients_orchestrator'
local RATING_LINE = 42

V111C.counters = { guarded = 0, late_calls = 0, delivered = 0 }
V111C._cell_active = false   -- raised by the craft cell around its own late call: the receipt stays unspent

local function _make_guarded_rating(token, fn)
   return function(...)
      if not token.alive then
         -- a rating asked for after its task was taken down (quit or load): ACE's closure would read a gone item
         local c = V111C.counters
         c.late_calls = c.late_calls + 1
         if c.delivered == 0 and not V111C._spy and not V111C._cell_active then
            c.delivered = 1
            log:always('V111 DELIVERED #1 a collect task rating was asked for after its task ended and answered 0 instead of running on the gone order')
         end
         return 0
      end
      return fn(...)
   end
end

-- Fixture surfaces (V111 cell only); inert unless the cell arms them.
V111C._test_make = _make_guarded_rating
V111C._spy = nil

local function _is_ace_line42_rating(fn)
   if type(fn) ~= 'function' then
      return false
   end
   local ok, d = pcall(debug.getinfo, fn, 'S')
   return ok and d and type(d.source) == 'string'
      and d.source:find(RATING_SRC, 1, true) ~= nil
      and d.linedefined == RATING_LINE
end

local function _shape_ok(fn, shape)
   local ok, d = pcall(debug.getinfo, fn, 'S')
   return ok and d and type(d.source) == 'string'
      and d.source:find(shape.src, 1, true) ~= nil
      and d.linedefined == shape.from
      and d.lastlinedefined == shape.to
end

local function _body(t)
   local TaskGroup = radiant.mods.require('stonehearth.services.server.tasks.task_group')
   assert(type(TaskGroup) == 'table', 'TaskGroup saknas')
   local old_create = TaskGroup.create_task
   assert(type(old_create) == 'function', 'create_task saknas')
   assert(rawget(TaskGroup, '_sperf_v111c') == nil, 'already wrapped')
   assert(_shape_ok(old_create, TG_SHAPE),
      'create_task matchar inte fryst stock-shape (fail-open)')
   local Task = radiant.mods.require('stonehearth.services.server.tasks.task')
   assert(type(Task) == 'table' and type(Task._destroy) == 'function', 'Task._destroy saknas')
   assert(_shape_ok(Task._destroy, TD_SHAPE),
      'Task._destroy matchar inte fryst stock-shape (fail-open)')

   t:mut(TaskGroup, '_sperf_v111c', true)
   t:fault('after_sentinel')   -- injection point for the cell's retry arm
   t:mut(TaskGroup, 'create_task', function(self, activity, args)
      if MPGate.latched() then return old_create(self, activity, args) end
      local spy0 = V111C._spy
      local forced = spy0 ~= nil and spy0.force_fn ~= nil
         and args ~= nil and rawequal(args.rating_fn, spy0.force_fn)
      if activity ~= 'stonehearth:collect_ingredient'
         or type(args) ~= 'table'
         or (not forced and not _is_ace_line42_rating(args.rating_fn)) then
         local spy = V111C._spy
         if spy and activity == 'stonehearth:collect_ingredient' then
            spy.unwrapped = (spy.unwrapped or 0) + 1
         end
         return old_create(self, activity, args)
      end
      local token = { alive = true }
      V111C.counters.guarded = V111C.counters.guarded + 1
      local args2 = {}
      for k, v in pairs(args) do
         args2[k] = v
      end
      args2.rating_fn = _make_guarded_rating(token, args.rating_fn)
      local task = old_create(self, activity, args2)
      -- Fixture-only pre-wrap hook: lets the cell place a foreign raw
      -- _destroy BEFORE the wrap decision, so the foreign branch below
      -- is testable through this exact code. Never set in production.
      local spyH = V111C._spy
      if spyH and type(spyH.pre_wrap) == 'function' then
         pcall(spyH.pre_wrap, task)
      end
      -- Terminal-invalidation guarantee (G-646 p6): the guarded rating
      -- is already installed in args2 at this point, so EVERY branch
      -- below must leave the token with a guaranteed terminal.
      if task ~= nil then
         local raw = rawget(task, '_destroy')
         if raw == nil and type(task._destroy) == 'function' then
            -- Normal class path: wrap the instance slot.
            local old_idestroy = task._destroy
            task._destroy = function(tself, ...)
               token.alive = false
               return old_idestroy(tself, ...)
            end
         elseif type(raw) == 'function' then
            -- Foreign raw slot: COMPOSITION-wrap the actual callable --
            -- token false first, then exact delegation to the foreign
            -- function (its return values, throws and call count are
            -- preserved: one call in -> exactly one foreign call).
            task._destroy = function(tself, ...)
               token.alive = false
               return raw(tself, ...)
            end
         else
            -- Non-callable raw slot: no terminal exists for this task,
            -- so fail closed NOW -- the guarded rating must never stay
            -- live without a guaranteed invalidation path.
            token.alive = false
         end
      else
         token.alive = false
      end
      local spy = V111C._spy
      if spy then
         spy[#spy + 1] = { task = task, token = token, guarded = args2.rating_fn }
      end
      return task
   end)
end

function V111C.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   if radiant.util.get_config('v111_collect_fix', true) == false then
      _installed = true   -- kill switch off is terminal for this boot
      log:always('PATCH v111_collect_fix SKIPPED (kill switch v111_collect_fix=false)')
      return
   end
   local ok, err = TXN.run('v111_collect_fix', _body)
   if ok then
      _installed = true   -- commit AFTER successful write (G-645 p2)
      log:always('PATCH v111_collect_fix INSTALLED (task seam: guarded rating_fn + instance _destroy token; TXN; exact body shapes)')
   else
      log:always('PATCH v111_collect_fix SKIPPED err=' .. tostring(err))
   end
end

-- Fixture surface (V111 cell): drive the install transactionally with
-- an optional fault arm, against the real slots. Cell gate only.
function V111C._test_txn(fault_arm)
   return TXN.run('v111_collect_fix', _body, fault_arm)
end

return V111C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1433c737
