--[[
   V-1369 AOC's test modules load only in a test session (gate v1369_fix, default on; kill switch
   mods.aoc.v1369_fix=false; mods.aoc.v1369_force=true leaves them out in a test session too, for the installs
   comparison; both VMs).

   The entry scripts load every module at each start (723 on the server, 2026-11-25). A file outside stonehearth/ and
   radiant/ costs the engine's slow path check (boost canonicalisation) and its compile: AOC's own code load was
   0.77-1.2 s of server CPU per session in the load map of 2026-11-25. About 190 of those files are test modules --
   cells, census, test matrices, test fixtures, the harness's switches, probes, profilers, samplers and experiments --
   whose install() does nothing outside a test session. Outside one, the entry scripts get a stub for them whose
   install() does nothing, and the files are not read.

   A test module is named by its file (PATTERNS). A file with such a name that carries a shipped fix -- a switch that
   is on by default -- is on SHIPPED and loads as before; tools/tests/test_modules.test.lua fails when a test-named
   file with a default-on switch is missing from SHIPPED, and when an entry script loads a test module past load().
   A test session is one the harness starts: telemetry or benchmark mode (lib/telemetry_gate), drive_rpc, play_report.
]]

local TM = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1369'))

-- the file name (last part of the module path) of a test module
TM.PATTERNS = { '_cell%d*$', 'cells?$', 'census', 'matrix%d*$', 'matrixcell$', '_fixture$', 'fixtures$', '2pfixture$',
                'harness', '_diag$', 'probe$', 'prof$', '_sampler$', 'experiment$' }
-- test-named files that carry a switch on by default
TM.SHIPPED = {
   ['patches.v061_census'] = true, ['patches.v084_cell'] = true, ['patches.v122_cell'] = true,
   ['patches.v128_cell'] = true, ['patches.v129_cell'] = true, ['patches.v131_census'] = true, ['patches.v139_census'] = true,
   ['patches.v540_cell'] = true, ['patches.v558_cell'] = true,
   ['patches.v156_probe'] = true, ['patches.v160_fixture'] = true, ['patches.v278_census'] = true,
   ['patches.v315_matrix'] = true, ['patches.v325_matrix'] = true, ['patches.v327_matrix'] = true,
   ['patches.v353_evalcensus'] = true, ['patches.v445_cell'] = true, ['patches.idle_census'] = true,
}

local _skip = nil
local _c = { left_out = 0, loaded = 0, t0 = nil, reported = {} }
TM.counters = _c
TM._deps = {
   get_config = function(key, default)
      local v = radiant.util.get_config(key, default)   -- not a tail call: get_config reads a fixed stack level
      return v
   end,
   telemetry = function() return require('lib.telemetry_gate').enabled() end,
   now_us = function() return require('lib.clock_us').now_us() end,
}

function TM.is_test(path)
   if type(path) ~= 'string' or path:sub(1, 8) ~= 'patches.' or TM.SHIPPED[path] then return false end
   local name = path:match('([^.]+)$') or ''
   for _, p in ipairs(TM.PATTERNS) do
      if name:find(p) then return true end
   end
   return false
end

-- Whether test modules are left out in this session (decided once).
function TM.skipping()
   if _skip ~= nil then return _skip end
   local D = TM._deps
   if D.get_config('v1369_fix', true) == false then
      _skip = false
      return _skip
   end
   local test = D.telemetry() or D.get_config('drive_rpc', false) == true or D.get_config('play_report', false) == true
   _skip = (not test) or D.get_config('v1369_force', false) == true
   return _skip
end

local NOOP = function() end

-- The module, or in a session that leaves test modules out a stub whose install() does nothing.
function TM.load(path)
   if TM.is_test(path) and TM.skipping() then
      _c.left_out = _c.left_out + 1
      return { install = NOOP, __aoc_left_out = path }
   end
   _c.loaded = _c.loaded + 1
   local m = require(path)   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

function TM.begin()
   if _c.t0 == nil then
      local ok, t = pcall(TM._deps.now_us)
      _c.t0 = ok and t or nil
   end
end

-- One row per VM when its entry script has loaded its modules.
function TM.done(ctx)
   if _c.reported[ctx] then return end
   _c.reported[ctx] = true
   local ms = -1
   pcall(function() ms = (TM._deps.now_us() - _c.t0) / 1000 end)
   local fix_on = TM._deps.get_config('v1369_fix', true) ~= false
   if not fix_on then
      log:always('PATCH v1369_fix SKIPPED (kill switch mods.aoc.v1369_fix=false)')
      return
   end
   if TM.skipping() then
      log:always('PATCH v1369_fix INSTALLED (%s: %d test modules left out; they load only in a test session)', tostring(ctx), _c.left_out)
      log:always('V1369 DELIVERED #1 the %s left out %d test modules; its entry script loaded in %.0f ms', tostring(ctx), _c.left_out, ms)
   else
      log:always('PATCH v1369_fix INSTALLED (%s: a test session loads all %d test modules; a player session leaves them out)', tostring(ctx), _c.loaded)
      log:always('V1369 TIMING %s entry script loaded in %.0f ms with the test modules', tostring(ctx), ms)
   end
end

function TM._reset()
   _skip = nil
   _c.left_out, _c.loaded, _c.t0, _c.reported = 0, 0, nil, {}
end

return TM
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1e5b6957
