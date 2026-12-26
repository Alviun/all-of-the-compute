--[[
   V-1714 A script error while a hearthling thinks no longer closes the game (gate v1714_fix, default on; kill switch
   mods.aoc.v1714_fix=false; server; MPGate first).

   The engine calls an action's own methods through one function (FUN_1810cb860: lua_gettable on the action, then
   lua_call), with nothing that catches an error. On a hearthling's thread the AI loop's own xpcall catches it
   (ai_component.lua:530-630), below an event the event manager does, and the engine calls a path search's callback with
   lua_pcall. When a step says no (reject), the engine starts the thought over from its own loop (FUN_181092550), and
   there nothing does: the error reaches the engine's panic handler, which closes the game. The log then says
   "lua panic. forcing application exit" and never names the error
   (research/panic_20261222: lease_component.lua:62 below reserve_entity.lua:33, errorJmp 0).

   Fix: every action class gets a pass-through on the methods the engine may call that way. It only does something when
   the engine called it with nothing below it on its Lua thread, which is exactly the case where an error would close
   the game. The engine makes these calls on a Lua thread of its own (the script host's callback thread, not the main
   one), so coroutine.running cannot tell them from a hearthling's thread; what is below the call can: a hearthling's
   thread always has the AI loop there.
   Then the call runs inside xpcall: the error is reported as the game reports every other script error, and
   the engine goes on as if the action had not found anything to do. That is also what is left of the thought when the
   event manager catches the same error. The action is not rejected: a reject makes the parent think again at once, and
   with the same thing at hand it would fail again without end.
   On a hearthling's thread and below any other script the action's own method is called as before, by a tail call.

   A thought starts the next one from inside the engine, so calls nest. An error is stopped at the innermost action, so
   it never has to cross the engine's frames, but only when nothing between that action and the outermost call could
   catch it itself: otherwise it is raised again, unchanged, for the one who would have caught it.

   The classes are taken as the AI component is given them, and wrapped at the next game loop, after every install that
   checks these methods. Not covered: the engine's calls to other functions than an action's own (a filter, a compound
   action's arguments, a task's progress callback) when they are the first thing on the stack.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1714'))
local _installed = false
local _c = { classes = 0, methods = 0, engine = 0, nested = 0, caught = 0, passed_on = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

-- run and start only happen on the hearthling's own thread
V.METHODS = { 'start_thinking', 'stop_thinking', 'stop', 'on_reject', 'should_start_thinking' }
V.MAX_REPORTS = 5    -- of one error text
V.MAX_TEXTS = 100    -- different texts in a session

local running, getinfo = coroutine.running, debug.getinfo
local xpcall, pcall, error, select = xpcall, pcall, error, select

local HANDLED, MAIN = {}, {}
local _open                      -- the Lua thread on which the engine called an action's method with nothing below it
local _f, _a1, _a2, _a3, _a4     -- the call _run makes; read before anything else can start
local _seen, _texts = {}, 0

local function _run()
   local f, a1, a2, a3, a4 = _f, _a1, _a2, _a3, _a4
   _f, _a1, _a2, _a3, _a4 = nil, nil, nil, nil, nil
   local r = f(a1, a2, a3, a4)   -- no tail call: _only_engine_between looks for this frame
   return r
end

local function _report(msg)
   _c.caught = _c.caught + 1
   local text = tostring(msg)
   local n = _seen[text]
   if not n then
      if _texts >= V.MAX_TEXTS then return end
      _texts = _texts + 1
      n = 0
   end
   _seen[text] = n + 1
   if n < V.MAX_REPORTS then radiant.default_xpcall_handler(msg) end
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1714 DELIVERED #2 a script error while the engine let a hearthling think was caught; the game would have closed: %s', text) end)
   end
end

-- both handlers run where the error is raised, so the report has the whole traceback
local function _on_error(msg)
   _report(msg)
   return HANDLED
end

-- Is there only the engine between this call and the outer one? Outwards from our _run: xpcall, the pass-through, then
-- exactly one C function (the ai method the outer action called) before the outer _run. A second one, or a pcall, may
-- have a catcher of its own (an event's trigger).
local function _only_engine_between()
   local l = 3
   while true do
      local i = getinfo(l, 'f')
      if not i then return false end
      if i.func == _run then break end
      l = l + 1
   end
   local c = 0
   l = l + 2
   while true do
      local i = getinfo(l, 'Sf')
      if not i then return false end
      if i.func == _run then return c == 1 end
      if i.what == 'C' then
         c = c + 1
         if c > 1 or i.func == pcall or i.func == xpcall then return false end
      end
      l = l + 1
   end
end

local function _on_nested_error(msg)
   if type(msg) == 'string' and msg:find('radiant_policy_rethrow', 1, true) then return msg end
   if not _only_engine_between() then return msg end
   _report(msg)
   return HANDLED
end

-- The first call of the engine's that came through here: the row an ordinary start is checked for
-- (benchmarks/expected_receipts.json). The first version was installed and never reached.
local function _first()
   if not V._cell_active then pcall(function() log:always('V1714 DELIVERED #1 the engine let a hearthling think with the guard below it') end) end
end

function V._guard(orig)
   return function(...)
      if MPGate.latched() or select('#', ...) > 4 then return orig(...) end   -- the engine sends four
      local thread = running() or MAIN
      if _open == thread then
         _c.nested = _c.nested + 1
         _f, _a1, _a2, _a3, _a4 = orig, ...
         local ok, r = xpcall(_run, _on_nested_error)
         if ok then return r end
         if r == HANDLED then return nil end
         _c.passed_on = _c.passed_on + 1
         error(r, 0)
      end
      if getinfo(2, 'l') then return orig(...) end
      _c.engine = _c.engine + 1
      if _c.engine == 1 then _first() end
      local outer = _open   -- a call on another thread inside this one has its own bottom
      _open = thread
      _f, _a1, _a2, _a3, _a4 = orig, ...
      local ok, r = xpcall(_run, _on_error)
      _open = outer
      if ok then return r end
      return nil
   end
end

local _known = setmetatable({}, { __mode = 'k' })   -- class -> 'waiting' until the sweep, then 'done'

-- wraps what the class has now, its own or its parent's; a class without a method stays without it
function V._wrap_class(cls)
   if type(cls) ~= 'table' or _known[cls] == 'done' then return false end
   _known[cls] = 'done'
   local any = false
   for _, m in ipairs(V.METHODS) do
      local fn = cls[m]
      if type(fn) == 'function' then
         rawset(cls, m, V._guard(fn))
         _c.methods = _c.methods + 1
         any = true
      end
   end
   if any then _c.classes = _c.classes + 1 end
   return any
end

local _pending, _queued = {}, false

function V._sweep()
   local list = _pending
   _pending, _queued = {}, false
   for i = 1, #list do pcall(V._wrap_class, list[i]) end
end

-- what the AI component was given: a class, or a compound factory around one. A task's action is a table that makes
-- TaskAction and TaskGroupAction objects; those two classes are taken at install.
function V._note(ctor)
   if type(ctor) ~= 'table' then return end
   local cls = rawget(ctor, '_base_action') or ctor
   if type(cls) ~= 'table' or _known[cls] or (cls == ctor and rawget(cls, 'instantiate_action')) then return end
   _known[cls] = 'waiting'
   _pending[#_pending + 1] = cls
   if not _queued then
      _queued = true
      radiant.on_game_loop_once('aoc v1714 action classes', V._sweep)
   end
end

function V._install(AIC, TaskAction, TaskGroupAction)
   assert(type(AIC) == 'table' and rawget(AIC, '_aoc_v1714') == nil, 'already patched')
   local add = AIC._add_action_to_index
   assert(type(add) == 'function', 'the AI component has no _add_action_to_index')
   assert(type(TaskAction) == 'table' and type(TaskAction.start_thinking) == 'function', 'TaskAction has another shape')
   assert(type(TaskGroupAction) == 'table' and type(TaskGroupAction.start_thinking) == 'function', 'TaskGroupAction has another shape')
   assert(type(running) == 'function' and type(getinfo) == 'function', 'the game\'s Lua lacks coroutine.running or debug.getinfo')
   AIC._aoc_v1714 = true
   AIC._add_action_to_index = function(self, key, ctor)
      pcall(V._note, ctor)
      return add(self, key, ctor)
   end
   V._note(TaskAction)
   V._note(TaskGroupAction)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1714_fix', true) == false then
      log:always('PATCH v1714_fix SKIPPED (kill switch mods.aoc.v1714_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.components.ai.ai_component'),
         radiant.mods.require('stonehearth.services.server.tasks.task_action'),
         radiant.mods.require('stonehearth.services.server.tasks.task_group_action'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1714', _c) end) end
   log:always('PATCH v1714_fix %s', ok and 'INSTALLED (a script error while the engine lets a hearthling think is reported and no longer closes the game)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 36b0bfd6
