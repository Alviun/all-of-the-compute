--[[
   V-389 (gate v389_fix, default ON since 2026-09-05, SP-only via lib.mp_gate;
   kill switch mods.aoc.v389_fix=false): ACE's waterfall no-change guard
   compares against `_sv.cube`, which NOTHING ever writes
   (ace_waterfall_component.lua:128; stock initialize creates no cube,
   waterfall_component.lua:21-32) -- so every fractional target-level
   change inside the same integer Y re-runs the full mutation block:
   Region3 clear/add, region_collision_shape set, destination rebuild
   and a waterfall_component_modified signal (:129-152).

   Fix per the binding dossier: a TRANSIENT AOC-owned signature (cube
   existence + minY/maxY + direction + cached location + the identity of
   _sv.region + the VALUE (emptiness and bounds) of _sv.region and of the
   destination region -- the destination component and its region are a
   fresh luabind wrapper per call in the game, 173252) substituted
   into the comparison only when the stock second argument is nil. The
   signature is INVALIDATED the moment the comparison decides that the
   mutation block will run (G-873: a block that throws half-way can never
   leave the old signature valid), commits only after the whole block
   completed, is invalidated again when direction/location/any identity
   changes, and starts empty after load (first pass always stock). `_sv`
   is never touched. Both ACE bodies are line-pinned as a pair (G-873:
   the active diff/update combination is locked, not a loose file match).

   Signal parity (G-792 contract): a same-signature hit skips ONLY the
   Region3/RCS/destination mutations. `waterfall_component_modified()`
   still fires, before stock's `mark_changed()`, exactly as in the stock
   block -- WaterSignalService consumers see every update.

   Cell (gate v389_cell): pure-logic arms on the substitution and
   invalidation helpers -- live counts need a waterfall carrier and
   belong to the O track.
]]

local V389 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v389'))
local _installed = false
local _c = { calls = 0, rebuilds = 0, avoided = 0, cell_avoided = 0, delivered = 0, signals_kept = 0, stock_first = 0, passthrough = 0, faults = 0 }
V389.counters = _c
-- Cell provenance (G-849): hits driven by the cell are booked in cell_avoided
-- and never consume the product receipt.
V389._in_cell = false
V389._value_bind = false

-- Current destination component and its region, if any (nil-safe for the
-- pure-logic cell, whose synthetic selves carry no entity).
local function _dest_ids(self)
   local e = self._entity
   local dest = e and e.get_component and e:get_component('destination') or nil
   local region = dest and dest.get_region and dest:get_region() or nil
   return dest, region
end
V389._dest_ids = _dest_ids

-- Value key of a boxed region that is EXACTLY one solid cube (ACE writes a single cube, :129-150), or 'empty'; nil
-- for anything else (unreadable, fragmented, holed) -> no signature, no hit, stock. Proof: a region lies inside its
-- bounding box, so equal bounds plus a voxel count (get_area) equal to the box volume means the identical voxel set;
-- a lost inner voxel keeps the bounds but lowers the area (G-1085).
function V389._bounds_key(boxed)
   local ok, k = pcall(function()
      local r = boxed:get()
      if r:empty() then return 'empty' end
      local b = r:get_bounds()
      local vol = (b.max.x - b.min.x) * (b.max.y - b.min.y) * (b.max.z - b.min.z)
      local area = r:get_area()
      if type(area) ~= 'number' or area ~= vol or vol <= 0 then return nil end
      return string.format('%d,%d,%d:%d,%d,%d#%d', b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z, area)
   end)
   return ok and k or nil
end

local function _sig_matches_env(self)
   -- The committed signature is only valid while direction, cached
   -- location and the region/destination objects are the ones it was
   -- built under (destination translates by direction; top/bottom are
   -- location-relative; a replaced region or destination must rebuild).
   local s = self._aoc_v389
   if not s then
      return false
   end
   local d = self._sv.direction
   local l = self._location
   local dx, dy, dz = d and d.x, d and d.y, d and d.z
   local lx, ly, lz = l and l.x, l and l.y, l and l.z
   if not (s.dx == dx and s.dy == dy and s.dz == dz
      and s.lx == lx and s.ly == ly and s.lz == lz) then
      return false
   end
   local ids = s.ids
   if type(ids) ~= 'table' then
      return false
   end
   -- _sv.region is a Lua-held object: identity holds.
   if not rawequal(ids.region, self._sv.region) then
      return false
   end
   if not V389._value_bind then
      -- accepted identity form (default): a fresh luabind wrapper for the same native object is no match, i.e. stock's
      -- rebuild (`==` would call the userdata __eq and throw, lua-pitfalls 15; V-584)
      local dest, dest_region = _dest_ids(self)
      return rawequal(ids.dest, dest) and rawequal(ids.dest_region, dest_region)
   end
   -- value form (gate v389_value_bind, default ON since G-1087; false = identity form): the destination component and its region come back
   -- as a FRESH luabind wrapper on every call in the game (173252: 13 calls, 13 rebuilds, 0 hits under identity), so
   -- they are bound by content: the component still exists and both regions are still exactly the solid cube the
   -- committed mutation wrote (bounds + full volume, _bounds_key). A read that throws or a non-cube -> stock.
   local ok, same = pcall(function()
      local dest, dest_region = _dest_ids(self)
      if dest == nil or dest_region == nil then return false end
      local rb, db = V389._bounds_key(self._sv.region), V389._bounds_key(dest_region)
      return rb ~= nil and db ~= nil and rb == ids.region_bounds and db == ids.dest_bounds
   end)
   return ok and same == true
end
V389._sig_matches_env = _sig_matches_env

local function _sig_cube(self)
   -- Fake cube-shaped view of the committed signature, accepted by
   -- stock _is_region_different (it reads only min.y/max.y).
   local s = self._aoc_v389
   if not s or not s.exists then
      return nil
   end
   return { min = { y = s.miny }, max = { y = s.maxy } }
end
V389._sig_cube = _sig_cube

-- Exposed for the cell: the comparison-side step. Returns stock's verdict;
-- on "different" the OLD signature is dropped before any mutation and the
-- new one is staged as pending; on "same" the mutations are skipped and
-- the modified signal is still sent.
function V389._compare(self, c1, cached, old_diff, signal)
   local diff = old_diff(self, c1, cached)
   if diff then
      -- The mutation block will run: the old signature can never again
      -- describe the geometry, so it dies here, before the first write.
      self._aoc_v389 = nil
      self._aoc_v389_pending = {
         exists = c1 ~= nil,
         miny = c1 and c1.min.y or nil,
         maxy = c1 and c1.max.y or nil,
      }
      if cached == nil then
         _c.stock_first = _c.stock_first + 1
      end
   else
      if V389._in_cell then _c.cell_avoided = _c.cell_avoided + 1 else _c.avoided = _c.avoided + 1 end
      -- Geometry unchanged: skip the mutations, keep the signal.
      signal(self)
      -- One bounded receipt per VM at the first real delivery.
      if _c.delivered == 0 and not V389._in_cell then
         _c.delivered = 1
         log:always('V389 DELIVERED #1 waterfall no-change cache hit avoided a rebuild')
      end
   end
   return diff
end

-- Exposed for the cell: the update-side step. Runs the stock update under
-- protection; a throw clears both the pending stage and the (already
-- dropped) signature and propagates; a clean return commits the pending
-- stage with the environment identities.
function V389._update(self, old_upd)
   _c.calls = _c.calls + 1
   if self._aoc_v389 ~= nil and not _sig_matches_env(self) then
      self._aoc_v389 = nil
   end
   self._aoc_v389_pending = nil
   local ok, r = pcall(old_upd, self)
   if not ok then
      _c.faults = _c.faults + 1
      self._aoc_v389 = nil
      self._aoc_v389_pending = nil
      error(r, 0)
   end
   local p = self._aoc_v389_pending
   if p then
      -- Whole mutation block completed: commit with environment and
      -- the identities the mutations were applied to. Weak values: a
      -- collected object reads nil, mismatches and rebuilds (safe).
      local d = self._sv.direction
      local l = self._location
      local dest, dest_region = _dest_ids(self)
      local rb, db = nil, nil
      if V389._value_bind then
         rb = V389._bounds_key(self._sv.region)
         db = dest_region and V389._bounds_key(dest_region) or nil
      end
      -- value form: unreadable or non-cube content -> no signature (the next update is stock)
      if not V389._value_bind or (rb ~= nil and db ~= nil) then
         self._aoc_v389 = {
            exists = p.exists, miny = p.miny, maxy = p.maxy,
            dx = d and d.x, dy = d and d.y, dz = d and d.z,
            lx = l and l.x, ly = l and l.y, lz = l and l.z,
            ids = setmetatable({ region = self._sv.region, dest = dest, dest_region = dest_region,
                                 region_bounds = rb, dest_bounds = db }, { __mode = 'v' }),
         }
      end
      _c.rebuilds = _c.rebuilds + 1
      self._aoc_v389_pending = nil
   end
   return r
end

local function _pin(WC, name, lo, hi)
   local fn = WC[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('ace_waterfall_component', 1, true)
      and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined)
      .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _get_class()
   local WC = radiant.mods.require('stonehearth.components.waterfall.waterfall_component')
   assert(type(WC) == 'table', 'WaterfallComponent missing')
   -- The active diff/update combination is locked as a pair: ACE
   -- ace_waterfall_component.lua _update_region :110-156 (calls
   -- _is_region_different(cube, self._sv.cube) at :128) and
   -- _is_region_different :158-163 (reads only existence and min/max y).
   _pin(WC, '_update_region', 110, 156)
   _pin(WC, '_is_region_different', 158, 163)
   return WC
end

-- The signal stock sends at the end of its mutation block (:152). On a
-- cache hit the block is skipped, so the hit path sends it itself, still
-- ahead of stock's mark_changed.
local function _signal_modified(self)
   local ws = rawget(_G, 'stonehearth_ace')
   ws = ws and ws.water_signal
   if ws and type(ws.waterfall_component_modified) == 'function' then
      ws:waterfall_component_modified(self._entity)
      _c.signals_kept = _c.signals_kept + 1
   end
end

local function _install_fix()
   local WC = _get_class()
   assert(rawget(WC, '_aoc_v389_installed') == nil, 'already patched')
   WC._aoc_v389_installed = true
   local old_upd = WC._update_region
   local old_diff = WC._is_region_different

   local MPG = require 'lib.mp_gate'
   WC._is_region_different = function(self, c1, c2)
      if MPG.latched() then return old_diff(self, c1, c2) end   -- SP-only
      if c2 ~= nil then
         -- Unknown future body that actually fills _sv.cube: stock.
         _c.passthrough = _c.passthrough + 1
         return old_diff(self, c1, c2)
      end
      return V389._compare(self, c1, _sig_cube(self), old_diff, _signal_modified)
   end

   WC._update_region = function(self)
      if MPG.latched() then return old_upd(self) end   -- SP-only
      return V389._update(self, old_upd)
   end
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local region_a = {}
   local dest_region_a = {}
   local dest_a = { get_region = function() return dest_region_a end }
   local mkself = function(o)
      o = o or {}
      local dest = o.dest or dest_a
      return {
         _sv = { direction = o.dir, region = o.region or region_a },
         _location = o.loc,
         _aoc_v389 = o.sig,
         _entity = { get_component = function(_, name) if name == 'destination' then return dest end end },
      }
   end
   local ok, err = pcall(function()
      -- arm1: no committed signature -> env mismatch -> stock first.
      check(_sig_matches_env(mkself({})) == false, 'arm1: empty signature -> stock')
      -- arm2: committed signature under same env matches.
      local dir = { x = 1, y = 0, z = 0 }
      local loc = { x = 5, y = 10, z = 5 }
      local function sig()
         return { exists = true, miny = -3, maxy = 0,
                  dx = 1, dy = 0, dz = 0, lx = 5, ly = 10, lz = 5,
                  ids = { region = region_a, dest = dest_a, dest_region = dest_region_a } }
      end
      check(_sig_matches_env(mkself({ dir = dir, loc = loc, sig = sig() })) == true,
         'arm2: same environment -> valid')
      -- arm3: direction change invalidates.
      check(_sig_matches_env(mkself({ dir = { x = 0, y = 0, z = 1 }, loc = loc, sig = sig() })) == false,
         'arm3: direction change -> invalid')
      -- arm4: location change invalidates.
      check(_sig_matches_env(mkself({ dir = dir, loc = { x = 5, y = 11, z = 5 }, sig = sig() })) == false,
         'arm4: location change -> invalid')
      -- arm5: signature cube view mirrors existence and y-range.
      local view = _sig_cube(mkself({ sig = sig() }))
      check(view ~= nil and view.min.y == -3 and view.max.y == 0,
         'arm5: cube view mirrors the y range')
      check(_sig_cube(mkself({ sig = { exists = false } })) == nil,
         'arm6: exists=false -> nil view')
      check(_sig_cube(mkself({})) == nil, 'arm7: no signature -> nil view')
      -- arm8: a replaced _sv.region invalidates.
      check(_sig_matches_env(mkself({ dir = dir, loc = loc, sig = sig(), region = {} })) == false,
         'arm8: new region -> invalid')
      -- arm9: a replaced destination component or destination region invalidates.
      local dest_b = { get_region = function() return dest_region_a end }
      check(_sig_matches_env(mkself({ dir = dir, loc = loc, sig = sig(), dest = dest_b })) == false,
         'arm9a: new destination -> invalid')
      local dest_c = { get_region = function() return {} end }
      check(_sig_matches_env(mkself({ dir = dir, loc = loc, sig = sig(), dest = dest_c })) == false,
         'arm9b: new destination region -> invalid')
      -- arm10: a signature without identities (older shape) never matches.
      local bare = sig(); bare.ids = nil
      check(_sig_matches_env(mkself({ dir = dir, loc = loc, sig = bare })) == false,
         'arm10: signature without identities -> stock')

      -- arm11 (G-873): the comparison that decides "different" drops the old
      -- signature BEFORE the mutation block; a throwing block then leaves no
      -- valid signature, so the next input at the OLD height rebuilds.
      local diff_stock = function(_, c1, c2)
         return (c1 == nil) ~= (c2 == nil) or (c1 ~= nil and (c1.min.y ~= c2.min.y or c1.max.y ~= c2.max.y))
      end
      local signals = 0
      local s11 = mkself({ dir = dir, loc = loc, sig = sig() })
      local cube_new = { min = { y = -5 }, max = { y = 0 } }
      local d11 = V389._compare(s11, cube_new, _sig_cube(s11), diff_stock, function() signals = signals + 1 end)
      check(d11 == true and s11._aoc_v389 == nil and s11._aoc_v389_pending ~= nil and s11._aoc_v389_pending.miny == -5,
         'arm11a: different -> old signature dropped before the mutation, new one staged')
      local threw = pcall(V389._update, s11, function(self) self._aoc_v389_pending = { exists = true, miny = -5, maxy = 0 }; error('native throw', 0) end)
      check(not threw and s11._aoc_v389 == nil and s11._aoc_v389_pending == nil,
         'arm11b: a throwing block commits nothing and clears the stage')
      local cube_old = { min = { y = -3 }, max = { y = 0 } }
      local d11c = V389._compare(s11, cube_old, _sig_cube(s11), diff_stock, function() signals = signals + 1 end)
      check(d11c == true, 'arm11c: the old height rebuilds after the fault (no stale signature)')
      -- arm12: a clean block commits and the same input is then a hit with the signal kept.
      local s12 = mkself({ dir = dir, loc = loc })
      local d12 = V389._compare(s12, cube_old, _sig_cube(s12), diff_stock, function() signals = signals + 1 end)
      V389._update(s12, function(self) self._aoc_v389_pending = self._aoc_v389_pending or { exists = true, miny = -3, maxy = 0 } end)
      local sig0 = signals
      local d12b = V389._compare(s12, cube_old, _sig_cube(s12), diff_stock, function() signals = signals + 1 end)
      check(d12 == true and s12._aoc_v389 ~= nil and d12b == false and signals == sig0 + 1,
         'arm12: clean commit, then a hit skips the mutations and keeps the signal')
   end)
   if not ok then fails[#fails + 1] = 'threw: ' .. tostring(err) end
   log:always('V389CELL %s arms=12 (live counts need a waterfall carrier, O track)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V389.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- content binding of the destination (G-1085 fixed, G-1087 C720 default GO): default ON; v389_value_bind=false is the
   -- kill switch back to the identity form
   V389._value_bind = radiant.util.get_config('v389_value_bind', true) ~= false
   if radiant.util.get_config('v389_fix', true) == true then
      local ok, err = pcall(_install_fix)
      log:always('PATCH v389_fix %s%s',
         ok and ('INSTALLED (transient waterfall no-change signature, invalidated before every mutation; signal kept on a hit; ' .. (V389._value_bind and 'destination bound by solid-cube content)' or 'destination bound by identity: kill switch v389_value_bind=false)')) or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v389_fix SKIPPED (kill switch mods.aoc.v389_fix=false)')
   end
   if radiant.util.get_config('v389_cell', false) == true then
      V389._in_cell = true
      local ok, err = pcall(_run_cell)
      V389._in_cell = false
      if not ok then
         log:always('V389CELL FAIL err=%s', tostring(err))
      end
   end
end

return V389
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 230e397e
