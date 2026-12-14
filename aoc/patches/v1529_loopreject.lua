--[[
   V-1529 An action that gives up inside a loop rejects the loop instead of stopping it with an error (gate v1529_fix,
   default on; kill switch mods.aoc.v1529_fix=false; server, with and without ACE; MPGate first).

   The game's loop action (ai/actions/loop_action.lua) gives the actions it loops its own ai table (:21-68): its
   reject calls self:_loop_reject (:44-46), a method the file never defines, and its clear_think_output asserts
   «loop actions do not support clear_think_output()» (:50-52). With enable_cpp_compound_action (the default) the
   table is wrapped in _radiant.ai.LuaAIContext (:69-71). A loop iteration whose step gives up after it gave a think
   output (a chase whose target is destroyed while it thinks, chase_entity_action.lua:125-135) clears the loop's
   output and stops at that assert (diagnostics d936f40d: 4 errors at 3 installs to 0.99.1). In the game the clear
   comes without a reject after it (cell loopreject, cells_fix_20261206_010207: one clear, no reject).

   Fix: the loop cannot rebuild one iteration, so an iteration that clears or rejects makes the whole loop reject
   through its own ai, as any action does when it can no longer be done: the loop's think timer is removed and the
   loop rejects once per think (a reject that clears first does not reject twice; start_thinking starts a new think).
   The table's clear_think_output is replaced while LooperAction:__init (:10-73) builds it (LuaAIContext is swapped for
   that call only) or, without the wrapper, after __init; the class gets the missing _loop_reject. MP runs the game's
   table.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1529'))
local _installed = false
local _c = { loops = 0, tables = 0, clears = 0, rejects = 0, repeats = 0, delegated_mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN = { 'LooperAction', '__init', { 'stonehearth/ai/actions/loop_action.lua' }, 10, 73, '4a0dfc80:4108' }

local FLAG = '_aoc_v1529_rejected'

local function _reject_loop(loop, ...)
   if rawget(loop, FLAG) then
      _c.repeats = _c.repeats + 1
      return
   end
   rawset(loop, FLAG, true)
   _c.rejects = _c.rejects + 1
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1529 DELIVERED #1 an action that gave up inside a loop rejected the loop')
   end
   pcall(function() loop:_destroy_think_timer() end)
   return loop._ai:reject(...)
end

function V._loop_reject(self, ...)
   return _reject_loop(self, ...)
end

-- the table the loop hands to the actions it loops: only clear_think_output changes
function V._edit(t, loop)
   if loop ~= nil and type(t) == 'table' and type(rawget(t, 'clear_think_output')) == 'function' then
      rawset(t, 'clear_think_output', function()
         _c.clears = _c.clears + 1
         return _reject_loop(loop, 'a loop iteration gave up its think output')
      end)
      _c.tables = _c.tables + 1
      return true
   end
   return false
end

function V._make_init(old, ctx)
   return function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ...)
      end
      _c.loops = _c.loops + 1
      local real = ctx and rawget(ctx, 'LuaAIContext')
      local swapped, wrapped = nil, false
      if real ~= nil then
         swapped = function(t, ...)
            wrapped = true
            local ok = pcall(V._edit, t, self)
            if not ok then _c.faults = _c.faults + 1 end
            return real(t, ...)
         end
         rawset(ctx, 'LuaAIContext', swapped)
      end
      local ok, err = pcall(old, self, ...)
      if swapped ~= nil and rawget(ctx, 'LuaAIContext') == swapped then rawset(ctx, 'LuaAIContext', real) end
      if not ok then error(err, 0) end
      -- without the C++ wrapper the table itself is the loop's ai
      if not wrapped then V._edit(rawget(self, '_action_ai'), self) end
   end
end

function V._install(C, matches, ctx)
   if type(C) ~= 'table' then error('LooperAction missing', 0) end
   if rawget(C, '_aoc_v1529') ~= nil then error('already patched', 0) end
   local fn = rawget(C, '__init')
   local ok, got = matches(fn, V.PIN)
   if not ok then error('LooperAction.__init is not the game\'s pinned body: ' .. tostring(got), 0) end
   if rawget(C, '_loop_reject') ~= nil then error('_loop_reject already exists', 0) end
   if type(rawget(C, '_destroy_think_timer')) ~= 'function' then error('_destroy_think_timer missing', 0) end
   local st = rawget(C, 'start_thinking')
   if type(st) ~= 'function' then error('start_thinking missing', 0) end
   if ctx ~= nil then
      local real = rawget(ctx, 'LuaAIContext')
      if real == nil then error('_radiant.ai.LuaAIContext missing', 0) end
      local probe = function() end
      rawset(ctx, 'LuaAIContext', probe)
      local stuck = rawget(ctx, 'LuaAIContext') == probe
      rawset(ctx, 'LuaAIContext', real)
      if not stuck or rawget(ctx, 'LuaAIContext') ~= real then error('_radiant.ai.LuaAIContext cannot be swapped', 0) end
   end
   rawset(C, '_aoc_v1529', true)
   rawset(C, '_loop_reject', V._loop_reject)
   rawset(C, 'start_thinking', function(self, ...)
      rawset(self, FLAG, nil)
      return st(self, ...)
   end)
   rawset(C, '__init', V._make_init(fn, ctx))
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1529_fix', true) == false then
      log:always('PATCH v1529_fix SKIPPED (kill switch mods.aoc.v1529_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.ai.actions.loop_action'), require('patches.v098_lazy_matmap').matches,
         rawget(_G, '_radiant') and _radiant.ai or nil)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1529', _c) end) end
   log:always('PATCH v1529_fix %s', ok and 'INSTALLED (an action that gives up inside a loop rejects the loop; MP runs the game\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e98ef0e9
