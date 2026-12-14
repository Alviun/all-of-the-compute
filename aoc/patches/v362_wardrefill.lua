--[[
   V362WARDREFILL -- passive siege refill can actually refill (V-362).

   Orange Pumpkin Ward configures passive_refill (five uses per hour,
   max 90; pumpkin_ward_orange.json:25-31). ACE's SiegeWeapon patch
   installs the hourly timer and lets _on_interval call refill_uses
   only when needs_refill() is true
   (ace_siege_weapon_component.lua:25-31) -- but the SAME patch makes
   needs_refill() unconditionally false whenever passive_refill is set
   (:58-65, to stop worker refill errands). The timer can therefore
   never reach the working stock refill path: a closed contradiction.

   Fix (gate v362_fix, default ON per G-399/R-362):
   needs_refill() stays untouched (false for passive ammo -- no worker
   errands, exactly as ACE intends). _on_interval is replaced with an
   exact-body-gated replica that calls the existing refill_uses(amount)
   when numeric num_uses < max_uses. Timer period, cap semantics
   (stock refill_uses owns the clamp), out-of-ammo transition,
   datastore marking and every unknown/non-passive siege weapon stay
   on the original path.

   Cell (gate v362_cell): mechanical arms on the replica -- 85 -> one
   refill_uses(amount) call, 90 (at cap) -> zero calls, 0 -> one call,
   unknown _sv shape -> delegates the ORIGINAL body, and needs_refill
   remains false for a passive json (no errand regression). The real
   orange-ward game-hour matrix (90->90, 85->90, 1->6, 0->5,
   save/load mid-interval, destroy, kill switch) is the booked live
   leg.
]]

local V362 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v362'))

local _installed = false
local _c = { intervals = 0, refills = 0, at_cap = 0, stock_delegated = 0 }
V362.counters = _c

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local SW = radiant.mods.require('stonehearth.components.siege_weapon.siege_weapon_component')
   assert(type(SW) == 'table', 'SiegeWeaponComponent saknas')
   assert(rawget(SW, '_sperf_v362') == nil, 'already patched')
   local fn = SW._on_interval
   assert(type(fn) == 'function', '_on_interval saknas')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('ace_siege_weapon_component', 1, true)
      and d.linedefined == 25 and d.lastlinedefined == 31,
      '_on_interval moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(type(SW.refill_uses) == 'function', 'refill_uses saknas')
   assert(type(SW.needs_refill) == 'function', 'needs_refill saknas')
   SW._sperf_v362 = true
   SW._sperf_v362_old = fn

   -- The passive timer refills below cap; needs_refill() stays false
   -- for passive ammo so no worker errands appear. Unknown state
   -- shapes delegate the original body untouched.
   SW._on_interval = function(self, amount)
      _c.intervals = _c.intervals + 1
      -- G-394 fail-closed gate: the fast path exists ONLY for
      -- explicitly passive_refill-configured weapons; non-passive or
      -- unknown config/state goes the original way untouched.
      local sv = self._sv
      local jsonc = self._json
      if type(jsonc) ~= 'table'
            or not jsonc.passive_refill
            or type(sv) ~= 'table'
            or type(sv.num_uses) ~= 'number'
            or type(sv.max_uses) ~= 'number' then
         _c.stock_delegated = _c.stock_delegated + 1
         return SW._sperf_v362_old(self, amount)
      end
      if sv.num_uses < sv.max_uses then
         _c.refills = _c.refills + 1
         return self:refill_uses(amount)
      end
      _c.at_cap = _c.at_cap + 1
   end
end

local function _run_cell()
   local SW = radiant.mods.require('stonehearth.components.siege_weapon.siege_weapon_component')
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   if rawget(SW, '_sperf_v362') == nil then
      log:always('V362CELL FAIL fails=[fixen inte installerad (v362_fix=true kravs)]')
      return
   end

   local function mk(num, max)
      local rec = { refill_args = {} }
      local inst = setmetatable({
         _sv = { num_uses = num, max_uses = max },
         _json = { passive_refill = { interval = '1h', amount = 5 } },
         refill_uses = function(_, amount)
            rec.refill_args[#rec.refill_args + 1] = amount
         end,
      }, { __index = SW })
      return inst, rec
   end

   -- Arm 1: below cap -> exactly one refill_uses(amount).
   local i1, r1 = mk(85, 90)
   i1:_on_interval(5)
   check(#r1.refill_args == 1 and r1.refill_args[1] == 5,
      'arm1: 85/90 ger exakt en refill(5)')

   -- Arm 2: at cap -> zero calls.
   local i2, r2 = mk(90, 90)
   i2:_on_interval(5)
   check(#r2.refill_args == 0, 'arm2: 90/90 ger noll refill')

   -- Arm 3: empty -> one call (stock refill_uses owns the clamp).
   local i3, r3 = mk(0, 90)
   i3:_on_interval(5)
   check(#r3.refill_args == 1, 'arm3: 0/90 ger en refill')

   -- Arm 4: unknown shape delegates the ORIGINAL body (which gates on
   -- needs_refill and therefore does nothing for passive ammo).
   local sd0 = _c.stock_delegated
   local i4, r4 = mk(nil, 90)
   i4._sv.num_uses = 'trasig'
   i4:_on_interval(5)
   check(_c.stock_delegated == sd0 + 1 and #r4.refill_args == 0,
      'arm4: okand shape gar originalvagen')

   -- Arm 5: needs_refill stays false for passive json -- no worker
   -- errand regression.
   local i5 = mk(10, 90)
   check(i5:needs_refill() == false, 'arm5: needs_refill fortsatt false for passiv')

   -- Arm 6 (G-394 red control): a NON-passive weapon must go the
   -- original way even with numeric state -- the fast path is gated
   -- on explicit passive_refill config.
   local sd1 = _c.stock_delegated
   local i6, r6 = mk(10, 90)
   i6._json = { reloadable = true }   -- non-passive config
   i6:_on_interval(5)
   check(_c.stock_delegated == sd1 + 1 and #r6.refill_args == 0,
      'arm6: icke-passiv gar originalvagen trots numerisk state')

   log:always('V362CELL %s arms=6 mutant_units=2 control_seen=2%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- Live game-hour matrix (gate v362_live; requires v362_fix), G-396
-- adjusted exact-tick form: ACE anchors the passive interval at
-- component activate (ace_siege_weapon_component.lua:9-15, json "1h",
-- amount 5), so the verdict is a CALENDAR timer at +90 game minutes
-- after creation -- exactly one tick (+60m) falls inside regardless of
-- game speed (boot 14's realtime 45 s window spanned two ticks because
-- the realtime->game conversion was wrong). Four REAL orange wards
-- 85/90/0/1 -> 90/90/5/6; ward 3 armed out-of-ammo must fire exactly
-- one ammo_status_changed {out_of_ammo=false}; needs_refill-event
-- ledger stays zero. Ward 5 (destroy arm) is destroyed at +30m, before
-- its first tick: zero events, zero errors. After the main verdict a
-- kill-switch phase restores the stock _on_interval, creates ward K
-- (0 uses) and proves at +90m that the stock path never refills a
-- passive ward, then reinstalls the fix.
local function _run_live(log)
   local Point3 = _radiant.csg.Point3
   local wards = {}
   local ammo_events = {}
   local errand_events = 0
   local listeners = {}
   local destroy_arm_events = 0
   local destroy_arm = nil
   local function mk_ward(i, num, arm_ooa, on_ammo, on_errand)
      local e = radiant.entities.create_entity('stonehearth_ace:gizmos:candledark:pumpkin_ward:orange')
      local g = radiant.terrain.get_point_on_terrain(Point3(14 + i * 4, 0, 32))
      radiant.terrain.place_entity_at_exact_location(e, g)
      local c = e:get_component('stonehearth:siege_weapon')
      if c and c._sv then
         c._sv.num_uses = num
         c.__saved_variables:mark_changed()
      end
      if arm_ooa and c then
         c._out_of_ammo = true   -- arm the out_of_ammo=false transition
      end
      listeners[#listeners + 1] = radiant.events.listen(e,
         'stonehearth:siege_weapon:ammo_status_changed', on_ammo)
      listeners[#listeners + 1] = radiant.events.listen(e,
         'stonehearth:siege_weapon:needs_refill', on_errand)
      return { e = e, c = c, start = num }
   end
   local ok_place, err_place = pcall(function()
      local starts = { 85, 90, 0, 1 }
      for i, num in ipairs(starts) do
         wards[i] = mk_ward(i, num, i == 3,
            function(args)
               ammo_events[#ammo_events + 1] = args and args.out_of_ammo
            end,
            function()
               errand_events = errand_events + 1
            end)
      end
      -- Destroy arm: ward 5 dies at +30m game, before its first tick.
      destroy_arm = mk_ward(5, 0, false,
         function() destroy_arm_events = destroy_arm_events + 1 end,
         function() destroy_arm_events = destroy_arm_events + 1 end)
      stonehearth.calendar:set_timer('sperf v362 destroy arm', '30m', function()
         pcall(radiant.entities.destroy_entity, destroy_arm.e)
      end)
   end)
   if not ok_place then
      log:always('V362LIVE FAIL err=%s', tostring(err_place))
      return
   end
   log:always('V362LIVE ARMED (4 wards 85/90/0/1, ward3 out-of-ammo-armerad, ward5 destroy-arm vid +30m; kalenderdom vid +90m speltid = exakt ETT tick)')
   stonehearth.calendar:set_timer('sperf v362 live check', '90m', function()
      local fails = {}
      local function check(cond, name)
         if not cond then fails[#fails + 1] = name end
      end
      local vals = {}
      local okC, errC = pcall(function()
         for i, w in ipairs(wards) do
            local n = w.c and w.c._sv and w.c._sv.num_uses or -1
            local mx = w.c and w.c._sv and w.c._sv.max_uses or -1
            vals[i] = n
            check(n <= mx, 'ward ' .. i .. ': aldrig over cap (' .. n .. '/' .. mx .. ')')
            if w.c then
               check(w.c:needs_refill() == false, 'ward ' .. i .. ': needs_refill fortsatt false')
            end
         end
         check(vals[1] == 90, 'ward1: 85 -> 90 (' .. tostring(vals[1]) .. ')')
         check(vals[2] == 90, 'ward2: 90 -> 90 (' .. tostring(vals[2]) .. ')')
         check(vals[3] == 5, 'ward3: 0 -> exakt 5 pa ETT tick (' .. tostring(vals[3]) .. ')')
         check(vals[4] == 6, 'ward4: 1 -> exakt 6 pa ETT tick (' .. tostring(vals[4]) .. ')')
         check(#ammo_events == 1 and ammo_events[1] == false,
            'ward3: exakt en ammo_status_changed{out_of_ammo=false} (' .. #ammo_events .. ')')
         check(errand_events == 0, 'noll needs_refill-events (' .. errand_events .. ')')
         check(destroy_arm_events == 0,
            'ward5 (destroyad +30m): noll events (' .. destroy_arm_events .. ')')
         for _, l in ipairs(listeners) do
            pcall(function() l:destroy() end)
         end
         listeners = {}
         for _, w in ipairs(wards) do
            pcall(radiant.entities.destroy_entity, w.e)
         end
      end)
      if not okC then
         log:always('V362LIVE FAIL err=%s', tostring(errC))
         return
      end
      log:always('V362LIVE %s n=[%s] ammo_events=%d errands=%d%s',
         #fails == 0 and 'PASS' or 'FAIL',
         table.concat(vals, ','), #ammo_events, errand_events,
         #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
      -- Kill-switch phase: restore the stock _on_interval, prove the
      -- stock path never refills a passive ward (needs_refill() is
      -- always false for passive_refill), then reinstall the fix.
      local okK, errK = pcall(function()
         local SW = require 'stonehearth.components.siege_weapon.siege_weapon_component'
         assert(type(SW._sperf_v362_old) == 'function', '_sperf_v362_old saknas')
         local fixed = SW._on_interval
         SW._on_interval = SW._sperf_v362_old
         local kw = mk_ward(6, 0, false, function() end, function() end)
         stonehearth.calendar:set_timer('sperf v362 killswitch verdict', '90m', function()
            local n = kw.c and kw.c._sv and kw.c._sv.num_uses or -1
            local pass = (n == 0)
            SW._on_interval = fixed
            for _, l in ipairs(listeners) do
               pcall(function() l:destroy() end)
            end
            pcall(radiant.entities.destroy_entity, kw.e)
            log:always('V362KILL %s n=%s (stockvagen refillar aldrig passiv ward; fixen ateraktiverad)',
               pass and 'PASS' or 'FAIL', tostring(n))
         end)
      end)
      if not okK then
         log:always('V362KILL FAIL err=%s', tostring(errK))
      end
   end)
end

function V362.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON since G-399/R-362: the full matrix (exact tick, cap,
   -- out-of-ammo event, zero errands, destroy, kill switch, save/load)
   -- is independently approved; kill switch: v362_fix=false.
   local want_fix = radiant.util.get_config('v362_fix', true) ~= false
   local want_cell = radiant.util.get_config('v362_cell', false) == true
   if not want_fix and not want_cell then
      log:always('PATCH v362_fix SKIPPED (kill switch v362_fix=false)')
      return
   end
   if want_fix then
      local ok, err = pcall(_install)
      log:always('PATCH v362_fix %s%s',
         ok and 'INSTALLED (passive siege refill below cap)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         pcall(function()
            local PC = require 'lib.perf_counters'
            PC.register('v362', _c)
         end)
      end
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v362 cell', 45000, function()
         local ok, err = pcall(_run_cell)
         if not ok then
            log:always('V362CELL FAIL err=%s', tostring(err))
         end
      end)
   end
   if want_fix and radiant.util.get_config('v362_live', false) == true then
      radiant.set_realtime_timer('sperf v362 live', 60000, function()
         local ok, err = pcall(_run_live, log)
         if not ok then
            log:always('V362LIVE FAIL err=%s', tostring(err))
         end
      end)
   end

   -- Save/load-mid-interval legs (Ottoman block). ACE re-anchors the
   -- passive interval at every activate incl. restore
   -- (ace_siege_weapon_component.lua:9-15), so after a load the next
   -- tick lands exactly +60 game minutes after restore -- deterministic.
   -- arm phase: two real wards (85, 0) placed; after their FIRST tick
   -- (+60m -> 90, 5) the external harness saves the game (anywhere
   -- inside the following interval). verify phase (in the boot that
   -- loads that save): re-find the wards via persisted ids, verdict at
   -- +90m: exactly one more tick (90 stays capped, 5 -> 10), zero
   -- needs_refill events, needs_refill() false.
   local saveleg = radiant.util.get_config('v362_saveleg', '')
   if want_fix and saveleg == 'arm' then
      radiant.set_realtime_timer('sperf v362 saveleg arm', 60000, function()
         local ok, err = pcall(function()
            local Point3 = _radiant.csg.Point3
            local ids = {}
            for i, num in ipairs({ 85, 0 }) do
               local e = radiant.entities.create_entity('stonehearth_ace:gizmos:candledark:pumpkin_ward:orange')
               radiant.terrain.place_entity_at_exact_location(e,
                  radiant.terrain.get_point_on_terrain(Point3(30 + i * 4, 0, 64)))
               local c = e:get_component('stonehearth:siege_weapon')
               if c and c._sv then
                  c._sv.num_uses = num
                  c.__saved_variables:mark_changed()
               end
               ids[i] = e:get_id()
            end
            radiant.util.set_global_config('mods.aoc.v362_saved_ward_ids',
               ids[1] .. ',' .. ids[2])
            log:always('V362SAVEARM wards=%s,%s (85,0); tick 1 om +60m -> spara DAREFTER, inom foljande intervall', ids[1], ids[2])
            stonehearth.calendar:set_timer('sperf v362 savearm tick1', '70m', function()
               log:always('V362SAVEARM TICK1 PASSERAD -- sparfonstret ar oppet')
            end)
         end)
         if not ok then
            log:always('V362SAVEARM FAIL err=%s', tostring(err))
         end
      end)
   end
   if want_fix and saveleg == 'verify' then
      radiant.set_realtime_timer('sperf v362 saveleg verify', 20000, function()
         local ok, err = pcall(function()
            -- Config round-trips through the save_pair harness are
            -- unreliable (settings restore) -- recover the two armed
            -- wards by URI scan at the arm phase's known coordinates
            -- (x=34/38, z=64..68 area) instead.
            local Point3 = _radiant.csg.Point3
            local Cube3 = _radiant.csg.Cube3
            local g = radiant.terrain.get_point_on_terrain(Point3(36, 0, 66))
            local found = {}
            for _, e in pairs(radiant.terrain.get_entities_in_cube(
               Cube3(Point3(28, g.y - 6, 58), Point3(46, g.y + 8, 74)))) do
               if e:is_valid() and e:get_uri() == 'stonehearth_ace:gizmos:candledark:pumpkin_ward:orange' then
                  found[#found + 1] = e
               end
            end
            table.sort(found, function(a, b)
               return radiant.entities.get_world_grid_location(a).x
                  < radiant.entities.get_world_grid_location(b).x
            end)
            assert(#found == 2, 'hittade ' .. #found .. ' wards i skannomradet (vantat 2)')
            local w1, w2 = found[1], found[2]
            assert(w1 and w1:is_valid() and w2 and w2:is_valid(),
               'wards overlevde inte laddningen')
            local c1 = w1:get_component('stonehearth:siege_weapon')
            local c2 = w2:get_component('stonehearth:siege_weapon')
            local n1, n2 = c1._sv.num_uses, c2._sv.num_uses
            log:always('V362SAVEVERIFY laddade varden n=[%s,%s] (vantat 90,5 efter tick 1)', tostring(n1), tostring(n2))
            local errands = 0
            local l1 = radiant.events.listen(w1, 'stonehearth:siege_weapon:needs_refill', function() errands = errands + 1 end)
            local l2 = radiant.events.listen(w2, 'stonehearth:siege_weapon:needs_refill', function() errands = errands + 1 end)
            stonehearth.calendar:set_timer('sperf v362 saveverify verdict', '90m', function()
               local m1 = c1._sv.num_uses
               local m2 = c2._sv.num_uses
               local pass = (n1 == 90 and n2 == 5 and m1 == 90 and m2 == 10
                  and c1:needs_refill() == false and c2:needs_refill() == false
                  and errands == 0)
               pcall(function() l1:destroy() end)
               pcall(function() l2:destroy() end)
               log:always('V362SAVEVERIFY %s pre=[%s,%s] post=[%s,%s] errands=%d (exakt ETT tick efter load, cap haller)',
                  pass and 'PASS' or 'FAIL', tostring(n1), tostring(n2),
                  tostring(m1), tostring(m2), errands)
            end)
         end)
         if not ok then
            log:always('V362SAVEVERIFY FAIL err=%s', tostring(err))
         end
      end)
   end
end

return V362
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1b1d3888
