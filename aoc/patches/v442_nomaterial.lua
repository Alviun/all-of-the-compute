--[[
   V-442 NO_MATERIAL sentinel guard (gate v442_fix, DEFAULT ON --
   G-679 p2 DEFAULT-GO; explicit false disables; G-584's minimal fix).

   Town:set_requested_task documents and passes the exact sentinel
   stonehearth.constants.construction.NO_MATERIAL for tasks that need
   no material (LadderBuilder and MiningZone; the sweep
   MAP_SWEEP_BUILDING2_FABRICATION_MATERIAL_2026-09-01 proved modern
   Building2 has 0/48 edges into this legacy requestmap path). Stock
   _update_build_mode_for_entity (town.lua:1200-1205) then calls
   _check_inventory_has_building_material for EVERY listed material,
   sentinel included. The ResourceMaterialTracker can never contain
   the sentinel in verified stock+ACE, so that call full-scans the
   backmap and can register the sentinel as a stuck material and
   start the attention effect -- and the remove path only reconciles
   materials that hold an alarm, which the sentinel never gets
   (:1292-1300 guard), so a sentinel stuck-entry also lacks cleanup.

   Minimal form per the G-584 contract: skip ONLY the material check
   when the material is exactly the sentinel. This wrap early-returns
   for that exact value; all real/modded materials run stock
   verbatim. The other two call sites cannot pass the sentinel
   (:1292 guards generation; :1273 requires an alarm the sentinel
   never gets), so the wrap is behaviorally identical to guarding
   the single unguarded call at :1204. Forward/backmap writes, task
   compute, activity, args and reconsideration are untouched; no new
   state, listener, timer or migration.
]]

local V442 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v442'))
local _installed = false

local _c = { calls = 0, sentinel_skips = 0, err = 0 }
V442.counters = _c

local function _install()
   local Town = radiant.mods.require('stonehearth.services.server.town.town')
   assert(type(Town) == 'table', 'Town saknas')
   assert(rawget(Town, '_sperf_v442') == nil, 'already patched')
   local fn = Town._check_inventory_has_building_material
   assert(type(fn) == 'function', 'materialcheck saknas')
   -- G-605 owner law: full normalized d.source (short_src truncates)
   -- against the exact stock suffix. The cell's cooperating probe is
   -- accepted ONLY by bound identity: the marker must carry exactly
   -- the current slot function AND an underlying stock function that
   -- itself passes the source check -- a boolean marker alone must
   -- never authorize a foreign body.
   local suffix = 'services/server/town/town.lua'
   local function _stock_src(fn2)
      local d2 = debug.getinfo(fn2, 'S')
      local src2 = tostring(d2.source):gsub('^@', ''):gsub('\\', '/'):lower()
      return src2:sub(-#suffix) == suffix
   end
   local probe = rawget(Town, '_sperf_v442_probe')
   local probe_ok = type(probe) == 'table'
      and probe.wrapper == fn
      and type(probe.under) == 'function'
      and _stock_src(probe.under)
   assert(_stock_src(fn) or probe_ok,
      'materialcheck foreign: ' .. tostring(debug.getinfo(fn, 'S').source))
   local sentinel = stonehearth.constants.construction.NO_MATERIAL
   assert(sentinel ~= nil, 'NO_MATERIAL-konstant saknas')
   Town._sperf_v442 = true

   local old_check = fn
   Town._check_inventory_has_building_material = function(self, building_material, ...)
      _c.calls = _c.calls + 1
      if building_material == sentinel then
         _c.sentinel_skips = _c.sentinel_skips + 1
         -- One bounded receipt per VM at the first real delivery.
         if _c.sentinel_skips == 1 then
            log:always('V442 DELIVERED #1 no-material sentinel skipped the inventory check')
         end
         return
      end
      return old_check(self, building_material, ...)
   end

   log:always('PATCH v442_fix INSTALLED (NO_MATERIAL sentinel skips the material check; real materials stock)')
   -- G-679 p2: the FINAL row is benchmark telemetry -- in a normal
   -- session that listen_once would linger forever. Register it only
   -- inside benchmark runs; a diagnostic registration failure must
   -- never turn the already installed product wrapper into a SKIP.
   if radiant.util.get_config('benchmark', false) == true then
      pcall(function()
         radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
            log:always('V442FIX FINAL calls=%d sentinel_skips=%d err=%d',
               _c.calls, _c.sentinel_skips, _c.err)
         end)
      end)
   end
end

function V442.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- G-679 p2 DEFAULT-GO: default ON; explicit false still disables.
   if radiant.util.get_config('v442_fix', true) == false then
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v442_fix SKIPPED err=' .. tostring(err))
   end
end

return V442
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 574a3aab
