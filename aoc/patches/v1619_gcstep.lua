--[[
   V-1619 (flow/hitches; default on, kill switch mods.aoc.v1619_fix=false; client VM only, so no MP gate).

   The engine's client loop runs the client Lua GC in a slice: lua_gc(STEP, 5) until 1 ms has passed or a cycle ends
   (the GC pump 0x180C74010, V-859). The deadline is tested only between steps, and one step's work is in proportion
   to the step multiplier (engine key lua.gc_step_mul, 400), so a large step runs far past the slice and small ones end
   near it. Multiplier 40 against 400: Rhekholm, still view (Codex G-1526, two starts): frames of at least 16.667 ms
   113 -> 83 and 111 -> 89; New Sumter, camera orbit, ABBA ABBA in one start (cells_fix_20261217_113459): 61 -> 28,
   frames of at least 50 ms 4 -> 1, the longest 806/82/135/132 -> 34/27/15/57 ms; the client heap alike for both.

   Fix: the client VM's step multiplier is set to STEPMUL at install. Lua's manual warns that a multiplier under 100
   can leave the collector behind the allocations; here the engine's slice keeps stepping until its deadline, but a
   long session is guarded all the same: GUARD_START_S after install the client heap becomes the guard's base, and
   every GUARD_S after that a heap above max(GUARD_FACTOR x base, base + GUARD_MIB) puts the multiplier the module found
   back for good (one row). A multiplier changed by someone else (another mod) is left to them and the module stops;
   one found other than the engine's 400 at install is left alone the same way, as V-1249 does on the server (G-1570).
   gc_tuning (mods.aoc.gc_enabled, default off) owns the GC settings when it is on. The server VM and V-1249 are not
   touched.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1619'))

local V = {}
V.STEPMUL = 40
V.ENGINE_STEPMUL = 400
V.GUARD_START_S = 120
V.GUARD_S = 30
V.GUARD_FACTOR = 1.5
V.GUARD_MIB = 256

local _installed, _on = false, false
local _found, _base, _timer, _t0 = nil, nil, nil, nil
local _c = { set = 0, checks = 0, guard_tripped = 0, stepped_aside = 0, base_mib = 0, heap_mib = 0 }
V.counters = _c

V._deps = {
   heap_mib = function() return collectgarbage('count') / 1024 end,
   setstepmul = function(v) return collectgarbage('setstepmul', v) end,
   now = function() return radiant.get_realtime() end,
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
}

function V.limit()
   return _base and math.max(_base * V.GUARD_FACTOR, _base + V.GUARD_MIB) or nil
end

local function _stop()
   _on = false
   if _timer then
      pcall(function() _timer:destroy() end)
      _timer = nil
   end
end

-- one guard check (the interval): the base after GUARD_START_S, then the limit, and whether the multiplier is still ours
function V.check()
   if not _on then return end
   _c.checks = _c.checks + 1
   local cur = V._deps.setstepmul(V.STEPMUL)
   if cur ~= V.STEPMUL then
      V._deps.setstepmul(cur)
      _c.stepped_aside = _c.stepped_aside + 1
      _stop()
      log:always('V1619 the client GC step multiplier was set to %s by someone else; left to them', tostring(cur))
      return
   end
   local heap = V._deps.heap_mib()
   _c.heap_mib = heap
   if _base == nil then
      if V._deps.now() - _t0 >= V.GUARD_START_S then
         _base = heap
         _c.base_mib = heap
      end
      return
   end
   if heap > V.limit() then
      V._deps.setstepmul(_found)
      _c.guard_tripped = _c.guard_tripped + 1
      _stop()
      log:always('V1619 guard: client heap %.1f MiB above %.1f MiB; the step multiplier is back to %s', heap, V.limit(), tostring(_found))
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1619_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1619_fix', true) == false then
      log:always('PATCH v1619_fix SKIPPED (kill switch mods.aoc.v1619_fix=false)')
      return
   end
   if radiant.util.get_config('gc_enabled', false) == true then
      log:always('PATCH v1619_fix SKIPPED (gc_tuning is on and owns the GC settings)')
      return
   end
   local aside = nil
   local ok, err = pcall(function()
      _t0 = V._deps.now()
      local found = V._deps.setstepmul(V.STEPMUL)
      assert(type(found) == 'number', 'no step multiplier')
      if found ~= V.ENGINE_STEPMUL then
         V._deps.setstepmul(found)
         aside = found
         return
      end
      _found = found
      _c.set = 1
      _on = true
      _timer = V._deps.interval('aoc v1619 gc guard', V.GUARD_S * 1000, function() pcall(V.check) end)
   end)
   if not ok then
      if type(_found) == 'number' then pcall(V._deps.setstepmul, _found) end
      _stop()
      log:always('PATCH v1619_fix SKIPPED err=%s', tostring(err))
      return
   end
   if aside ~= nil then
      _c.stepped_aside = _c.stepped_aside + 1
      log:always('PATCH v1619_fix SKIPPED (the client GC step multiplier is %s, not the engine\'s %d: left to whoever set it)',
         tostring(aside), V.ENGINE_STEPMUL)
      return
   end
   pcall(function() require('lib.perf_counters').register('v1619', _c) end)
   log:always('PATCH v1619_fix INSTALLED (the client GC works in smaller steps: step multiplier %s -> %d; memory guard from %d s)',
      tostring(_found), V.STEPMUL, V.GUARD_START_S)
end

function V.on() return _on end
function V.found() return _found end
function V.base() return _base end

function V._reset()
   _stop()
   _installed, _found, _base, _t0 = false, nil, nil, nil
   for k in pairs(_c) do _c[k] = 0 end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 063536f7
