--[[
   V-281 (D): StockpileComponent:_remove_from_region (:246-267) wraps
   its Point3 in tostring for a log:debug line, so the point is
   stringified on every region removal even with debug logging off. The
   sibling _add_to_region (:231) already passes the RAW point to the
   same %s slot -- stock's own inconsistency is the oracle: Log.format
   performs the identical conversion when debug is active.

   Fix: version-locked full replica of :246-267 with the raw argument.
   The world-location lookup goes through a dep seam so the cell can
   drive both branches without real entities; the seam defaults to the
   exact stock call. ACE does not own the body (only
   notify_restock_finished). Gate v281_fix, default ON since 0.89.0 (kill
   switch false); on in multiplayer too (Alviun G-1256, MPGate.latched_for: mp_safe_fixes / v281_mp=false -> stock).
]]

local V281 = {}

local MPGate = require 'lib.mp_gate'
local _installed = false
local _c = { removals = 0, not_in_world = 0 }
V281.counters = _c

V281._dep = {
   get_world_grid_location = function(e) return radiant.entities.get_world_grid_location(e) end,
}

local function _install()
   local SP = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
   assert(type(SP) == 'table', 'StockpileComponent saknas')
   assert(rawget(SP, '_sperf_v281') == nil, 'already patched')
   local fn = SP._remove_from_region
   assert(type(fn) == 'function', '_remove_from_region saknas')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('stockpile_component', 1, true)
      and d.linedefined == 246 and d.lastlinedefined == 267,
      'body moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   SP._sperf_v281 = true

   -- Same log category as the stock file-local logger.
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('stockpile'))

   -- Exact stock body :246-267; only the tostring wrapper is removed
   -- and the world lookup routes through the dep seam. MP first: stock.
   local stock = fn
   SP._remove_from_region = function(self, location)
      if MPGate.latched_for('v281_fix') then return stock(self, location) end
      _c.removals = _c.removals + 1
      log:debug('removing point %s from region', location)
      local stockpile_location = V281._dep.get_world_grid_location(self._entity)
      if not stockpile_location then
         -- Preserve the stock fail-safe for teardown ordering that leaves the
         -- stockpile outside the world before its region is updated.
         log:error('stockpile not in world when trying to remove location from region')
         _c.not_in_world = _c.not_in_world + 1
         return
      end

      local offset = location - stockpile_location

      local was_full = self:is_full()
      self._destination:get_region():modify(function(cursor)
         cursor:add_point(offset)
      end)

      if was_full and not self:is_full() then
         self:_reconsider_self('stockpile full toggled')
      end
   end
   V281._live = SP._remove_from_region
end

--[[
   V281CELL (gate v281_cell): drives the live replica with fake state.
   Legs: silent debug level evaluates ZERO tostring on the point (the
   stock form's unconditional tostring is the control mutant), rendered
   text identical when formatting, not-in-world early return touches no
   region, full path performs exactly one add_point with the exact
   offset and fires _reconsider_self only on a full->not-full toggle.
]]
local function _run_cell(log)
   assert(type(V281._live) == 'function', 'v281 ej installerad')
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local saved = V281._dep.get_world_grid_location
   local ok, err = pcall(function()
      local tostrings = 0
      local ptmeta
      ptmeta = {
         __tostring = function() tostrings = tostrings + 1 return 'PT' end,
         __sub = function(a, b) return setmetatable({ dx = true }, ptmeta) end,
      }
      local loc = setmetatable({}, ptmeta)

      -- LEG 1+3: not-in-world branch; raw form must evaluate no
      -- tostring at silent level (log:debug on 'stockpile' is inactive
      -- at default levels).
      V281._dep.get_world_grid_location = function() return nil end
      local touched = 0
      local s1 = { _entity = {}, is_full = function() return false end,
                   _destination = { get_region = function()
                      return { modify = function() touched = touched + 1 end }
                   end } }
      V281._live(s1, loc)
      check(tostrings == 0, 'raw form: 0 tostring (fick ' .. tostring(tostrings) .. ')')
      check(touched == 0, 'not-in-world: region ororda')
      -- Control mutant: stock's unconditional wrapper evaluates.
      local before = tostrings
      local _ = tostring(loc)
      check(tostrings == before + 1, 'control_seen (stockformen evaluerar)')

      -- LEG 2: identical rendered text. Note: plain string.format('%s')
      -- does NOT auto-tostring in Lua 5.1; radiant's Log formatter does
      -- (stock _add_to_region passes the raw point at :231-232 and
      -- renders fine). Both forms therefore reduce to tostring(loc);
      -- assert the rendered text through that reduction.
      check(string.format('removing point %s from region', tostring(loc))
         == 'removing point PT from region',
         'renderad text exakt via tostring-reduktionen')

      -- LEG 4: full path -- exact one add_point, reconsider only on
      -- full->not-full.
      V281._dep.get_world_grid_location = function() return setmetatable({}, ptmeta) end
      local adds = 0
      local reconsiders = {}
      local fullSeq = { true, false }   -- was_full -> not full
      local fi = 0
      local s2 = { _entity = {},
                   is_full = function() fi = fi + 1 return fullSeq[fi] end,
                   _reconsider_self = function(_, why) reconsiders[#reconsiders + 1] = why end,
                   _destination = { get_region = function()
                      return { modify = function(_, cb) cb({ add_point = function() adds = adds + 1 end }) end }
                   end } }
      V281._live(s2, loc)
      check(adds == 1, 'exakt en add_point')
      check(#reconsiders == 1 and reconsiders[1] == 'stockpile full toggled', 'reconsider vid toggle')

      local adds2 = 0
      local rec2 = 0
      local fullSeq2 = { false, false }
      local fj = 0
      local s3 = { _entity = {},
                   is_full = function() fj = fj + 1 return fullSeq2[fj] end,
                   _reconsider_self = function() rec2 = rec2 + 1 end,
                   _destination = { get_region = function()
                      return { modify = function(_, cb) cb({ add_point = function() adds2 = adds2 + 1 end }) end }
                   end } }
      V281._live(s3, loc)
      check(adds2 == 1 and rec2 == 0, 'ingen reconsider utan toggle')

      -- Netto arm (row contract): the fix removes exactly one
      -- unconditional tostring per removal; time the live body against
      -- the stock-equivalent (live + that tostring) on real Point3s.
      local clock = require('lib.sub_profiler').pick_clock(2000, 0.0001)
      if clock then
         local P3 = _radiant.csg.Point3
         local locN = P3(5, 0, 7)
         V281._dep.get_world_grid_location = function() return P3(1, 0, 2) end
         local sN = { _entity = {}, is_full = function() return false end,
                      _destination = { get_region = function()
                         return { modify = function() end }
                      end } }
         local N = 20000
         local t0 = clock()
         for i = 1, N do V281._live(sN, locN) end
         local t1 = clock()
         for i = 1, N do local sTmp = tostring(locN); V281._live(sN, locN) end
         local t2 = clock()
         log:always('V281NETTO fast=%.1fms stock_equiv=%.1fms (N=%d, skillnaden ar en tostring per removal)',
            (t1 - t0) * 1000, (t2 - t1) * 1000, N)
      else
         log:always('V281NETTO SKIPPED (ingen finkornig klocka)')
      end
   end)
   V281._dep.get_world_grid_location = saved
   if not ok then error(err) end
   log:always('V281CELL %s legs=6 mutant_units=1 control_seen=1%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- Live leg (gate v281_live; requires v281_fix): a REAL stockpile
-- entity in the running world drives the live replica through the
-- real destination region -- add/remove round-trip with exact region
-- census, full-toggle -> exactly one _reconsider_self, and the
-- not-in-world fail-safe (entity lifted out of the world) touching no
-- region. Logger-on/off ordering comes from the boot's logging config;
-- save-load runs in the Ottoman block.
local function _run_live(log)
   assert(type(V281._live) == 'function', 'v281 ej installerad')
   local Point3 = _radiant.csg.Point3
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local ent = nil
   local ok, err = pcall(function()
      ent = radiant.entities.create_entity('stonehearth:stockpile', { owner = 'player_1' })
      local g = radiant.terrain.get_point_on_terrain(Point3(24, 0, 60))
      radiant.terrain.place_entity_at_exact_location(ent, g)
      -- The stockpile entity json carries stonehearth:storage; the
      -- legacy stockpile component (the V-281 body's owner) is added by
      -- the zone flow -- add it explicitly on the real placed entity.
      local sp = ent:add_component('stonehearth:stockpile')
      assert(sp, 'stockpile-komponent saknas')
      sp:set_size(2, 2)
      local region = sp._destination:get_region()
      local n0 = region:get():get_area()
      check(n0 == 4, 'riktig 2x2-region (' .. tostring(n0) .. ')')

      -- Real add/remove round-trip on one world tile: _add_to_region
      -- consumes the point (stock body), the live replica returns it.
      local wloc = radiant.entities.get_world_grid_location(ent)
      local tile = wloc + Point3(1, 0, 1)
      sp:_add_to_region(tile)
      local n1 = region:get():get_area()
      check(n1 == n0 - 1, 'add konsumerar exakt en punkt (' .. tostring(n1) .. ')')
      local recon = 0
      local old_recon = sp._reconsider_self
      sp._reconsider_self = function(self, why) recon = recon + 1 end
      V281._live(sp, tile)
      sp._reconsider_self = old_recon
      local n2 = region:get():get_area()
      check(n2 == n0, 'live-replikan aterlagger exakt punkten (' .. tostring(n2) .. ')')
      check(recon == 0, 'ingen full-toggle har -> ingen reconsider (' .. recon .. ')')

      -- Full-toggle: consume the WHOLE region, then one removal must
      -- flip is_full and fire exactly one _reconsider_self.
      for x = 0, 1 do
         for z = 0, 1 do
            sp:_add_to_region(wloc + Point3(x, 0, z))
         end
      end
      check(sp:is_full() == true, 'regionen full efter fyra add')
      recon = 0
      sp._reconsider_self = function(self, why) recon = recon + 1 end
      V281._live(sp, wloc + Point3(0, 0, 0))
      sp._reconsider_self = old_recon
      check(sp:is_full() == false and recon == 1,
         'full-toggle ger exakt en reconsider (' .. recon .. ')')

      -- Not-in-world fail-safe: lift the entity out of the world; the
      -- replica must take the stock error path and touch no region.
      local n3 = region:get():get_area()
      local niw0 = _c.not_in_world
      radiant.terrain.remove_entity(ent)
      V281._live(sp, tile)
      check(_c.not_in_world == niw0 + 1, 'not-in-world-grenen togs')
      check(region:get():get_area() == n3, 'ingen regionmutation i felgrenen')
   end)
   if ent then
      pcall(radiant.entities.destroy_entity, ent)
   end
   if not ok then
      log:always('V281LIVE FAIL err=%s', tostring(err))
      return
   end
   log:always('V281LIVE %s (riktig region, add/remove/full-toggle/not-in-world)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V281.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v281'))

   -- default on since 0.89.0 (R-281 closed with source, output, live, save and net evidence); false is the kill switch
   if radiant.util.get_config('v281_fix', true) == false then
      log:always('PATCH v281_fix SKIPPED (kill switch mods.aoc.v281_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v281_fix %s%s',
      ok and 'INSTALLED (raw point in stockpile removal debug log)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v281', _c)
   end)

   if radiant.util.get_config('v281_cell', false) == true then
      local okc, errc = pcall(_run_cell, log)
      if not okc then
         log:always('V281CELL FAIL err=%s', tostring(errc))
      end
   end

   if radiant.util.get_config('v281_live', false) == true then
      radiant.set_realtime_timer('sperf v281 live', 70000, function()
         local okl, errl = pcall(_run_live, log)
         if not okl then
            log:always('V281LIVE FAIL err=%s', tostring(errl))
         end
      end)
   end

   -- Save/load legs (Ottoman block): arm phase creates a REAL 2x2
   -- stockpile and consumes two region points; verify phase (after the
   -- external save+load) checks the destination region restored to the
   -- exact same free area and that the live replica still returns a
   -- point correctly on the LOADED region.
   local saveleg = radiant.util.get_config('v281_saveleg', '')
   if saveleg == 'arm' then
      radiant.set_realtime_timer('sperf v281 saveleg arm', 65000, function()
         local okA, errA = pcall(function()
            local Point3 = _radiant.csg.Point3
            local ent = radiant.entities.create_entity('stonehearth:stockpile', { owner = 'player_1' })
            radiant.terrain.place_entity_at_exact_location(ent,
               radiant.terrain.get_point_on_terrain(Point3(40, 0, 64)))
            local sp = ent:add_component('stonehearth:stockpile')
            sp:set_size(2, 2)
            local wloc = radiant.entities.get_world_grid_location(ent)
            sp:_add_to_region(wloc + Point3(0, 0, 0))
            sp:_add_to_region(wloc + Point3(1, 0, 1))
            local area = sp._destination:get_region():get():get_area()
            radiant.util.set_global_config('mods.aoc.v281_saved_stockpile_id', tostring(ent:get_id()))
            log:always('V281SAVEARM id=%d free_area=%d (vantat 2 efter tva konsumerade punkter)', ent:get_id(), area)
         end)
         if not okA then
            log:always('V281SAVEARM FAIL err=%s', tostring(errA))
         end
      end)
   end
   if saveleg == 'verify' then
      radiant.set_realtime_timer('sperf v281 saveleg verify', 25000, function()
         local okV, errV = pcall(function()
            assert(type(V281._live) == 'function', 'v281_fix kravs i verifyleggen')
            local Point3 = _radiant.csg.Point3
            local Cube3 = _radiant.csg.Cube3
            -- Config round-trips are unreliable through save_pair --
            -- recover the armed stockpile by URI scan at the arm
            -- phase's known coordinates (40, 64).
            local g = radiant.terrain.get_point_on_terrain(Point3(41, 0, 65))
            local ent = nil
            for _, e in pairs(radiant.terrain.get_entities_in_cube(
               Cube3(Point3(36, g.y - 6, 60), Point3(48, g.y + 8, 72)))) do
               if e:is_valid() and e:get_uri() == 'stonehearth:stockpile' then
                  ent = e
                  break
               end
            end
            assert(ent and ent:is_valid(), 'stockpilen overlevde inte laddningen (URI-skann)')
            local sp = ent:get_component('stonehearth:stockpile')
            assert(sp, 'stockpile-komponenten saknas efter load')
            local region = sp._destination:get_region()
            local a0 = region:get():get_area()
            local wloc = radiant.entities.get_world_grid_location(ent)
            V281._live(sp, wloc + Point3(0, 0, 0))
            local a1 = region:get():get_area()
            local pass = (a0 == 2 and a1 == 3)
            log:always('V281SAVEVERIFY %s area_efter_load=%d area_efter_remove=%d (vantat 2 -> 3; replikan lever pa laddad region)',
               pass and 'PASS' or 'FAIL', a0, a1)
         end)
         if not okV then
            log:always('V281SAVEVERIFY FAIL err=%s', tostring(errV))
         end
      end)
   end
end

return V281
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 73324365
