--[[
   V-573 (gate v573_fix, default ON since its fix/control cells, kill switch false; SP-only via
   lib.mp_gate): stock LadderBuilder:grow_ladder (services/server/build/ladder_builder.lua:368-407; ACE's
   ace_ladder_builder.lua does not override it) picks every new rung inside its region modify callback by scanning
   from the end it grows from (:388-397), one r:contains per already-built rung. A full height-H build therefore makes
   H(H+1)/2 contains calls going up and one fewer going down (build_ladder_adjacent_action.lua:69-74 grows two rungs
   per call).

   Fix: a pinned replica of :368-407 whose only change is inside each existing modify callback, after the original
   top read: fresh area and bounds reads give the scan's rung directly when the region is one contiguous 1x1 column
   touching the end the scan starts from. Fast path: positive integer top, non-empty region with x,z exactly [0,1),
   integer y bounds within [0, top] and area == maxY - minY. Up: minY == 0 and maxY < top -> rung maxY. Down:
   maxY == top and minY > 0 -> rung minY - 1. Everything else (full column, holes, two-ended builds, empty, unknown or
   malformed shapes, a failing extra read) runs the original scan in the same callback; a modify is never replayed.
   Top/completion reads, callback and point order, growth_speed and every log argument (including the final bounds)
   are the original's; no batching, cache, lease or saved field. MPGate.latched_for('v573_fix') first -> the captured original.

   Receipt: one bounded `V573 DELIVERED #1` after the first real (non-cell) modify whose rung came from the fast path.
   Callbacks while V573._cell_active is set book cell_fast/cell_scan and never consume it.
]]

local MPGate = require 'lib.mp_gate'

local Point3 = _radiant.csg.Point3

local V573 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v573'))
local _installed = false
local _c = { calls = 0, fast = 0, scan = 0, saved = 0, read_fail = 0, cell_fast = 0, cell_scan = 0,
             delegated_mp = 0, delivered = 0 }
V573.counters = _c
V573._cell_active = false
V573.orig = nil

local LB = 'services/server/build/ladder_builder.lua'
local PINS = {
   grow_ladder = { LB, 368, 407, '663c0169:1820' },
   is_ladder_finished = { LB, 335, 359, 'eaec4c3b:1182' },
}
V573.PINS = PINS

function V573.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

-- normalized source ends with `suffix` on a '/' boundary
local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V573.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local function _int(v)
   return type(v) == 'number' and v == math.floor(v)
end

-- the extra reads, in one protected call: nil for an empty region
local function _shape(r)
   local area = r:get_area()
   if type(area) ~= 'number' or not (area > 0) then return nil end
   local b = r:get_bounds()
   local lo, hi = b.min, b.max
   return area, lo.x, lo.y, lo.z, hi.x, hi.y, hi.z
end

-- The rung the original scan picks, and the contains calls that scan makes, when r is one contiguous 1x1 column
-- touching the scan's start end; nil otherwise (the caller then runs the original scan). Never throws.
function V573.fast_rung(r, top, direction)
   if not (_int(top) and top >= 1) then return nil end
   local ok, area, x0, y0, z0, x1, y1, z1 = pcall(_shape, r)
   if not ok then
      _c.read_fail = _c.read_fail + 1
      return nil
   end
   if area == nil or x0 ~= 0 or z0 ~= 0 or x1 ~= 1 or z1 ~= 1 then return nil end
   if not (_int(y0) and _int(y1) and y0 >= 0 and y1 <= top and y1 - y0 == area) then return nil end
   if direction == 'up' then
      -- the scan reads y = 0..maxY (maxY is free)
      if y0 == 0 and y1 < top then return y1, y1 + 1 end
   else
      -- the scan reads y = top-1 .. minY-1, but never y = 0
      if y1 == top and y0 > 0 then return y0 - 1, (y0 > 1) and (y1 - y0 + 1) or (y1 - 1) end
   end
   return nil
end

local function _book(self, direction, rung_y, saved)
   if V573._cell_active then
      if saved then _c.cell_fast = _c.cell_fast + 1 else _c.cell_scan = _c.cell_scan + 1 end
      return
   end
   if not saved then
      _c.scan = _c.scan + 1
      return
   end
   _c.fast = _c.fast + 1
   _c.saved = _c.saved + saved
   if _c.delivered == 0 then
      _c.delivered = 1
      pcall(function()
         log:always('V573 DELIVERED #1 ladder %s grew rung %d %s without rescanning its built rungs (%d contains calls skipped)',
            tostring(self._sv.ladder), rung_y, tostring(direction), saved)
      end)
   end
end

-- stock ladder_builder.lua:368-407; only the rung choice inside the modify callback (:388-398) gains the fast path
function V573._grow(self, direction, growth_speed)
   growth_speed = math.max(growth_speed or 1, 1)

   if self:is_ladder_finished('build') then
      self._log:spam('ladder is already finished in grow_ladder')
      return
   end

   local ladder_component = self._sv.ladder:get_component('stonehearth:ladder')
   local vpr_component = self._sv.ladder:get_component('vertical_pathing_region')

   local rungs_built = 0
   while rungs_built < growth_speed and not self:is_ladder_finished('build') do
      local took, saved   -- booked only after the modify returned
      vpr_component:get_region():modify(function(r)
            local rung
            local top = ladder_component:get_desired_height()

            -- bounds alone never decide (stock :385-386: two-ended, interrupted builds); the fast path also
            -- requires area == height, i.e. one contiguous column
            local fast_y, fast_saved = V573.fast_rung(r, top, direction)
            if fast_y then
               rung = Point3(0, fast_y, 0)
               took, saved = fast_y, fast_saved
            elseif direction == 'up' then
               rung = Point3(0, 0, 0)
               while rung.y < top and r:contains(rung) do
                  rung.y = rung.y + 1
               end
               took = rung.y
            else
               rung = Point3(0, top - 1, 0)
               while rung.y > 0 and r:contains(rung) do
                  rung.y = rung.y - 1
               end
               took = rung.y
            end
            self._log:spam('adding point %d to ladder while growing %s', rung.y, direction)

            r:add_point(rung)

            self._log:spam('ladder bounds are now %s', r:get_bounds())
         end)
      if took ~= nil then
         _book(self, direction, took, saved)
      end
      rungs_built = rungs_built + 1
   end
end

function V573._wrap(C)
   local old = rawget(C, 'grow_ladder')
   V573.orig = old
   C._aoc_v573 = true
   C.grow_ladder = function(self, direction, growth_speed)
      if MPGate.latched_for('v573_fix') then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, direction, growth_speed)
      end
      _c.calls = _c.calls + 1
      return V573._grow(self, direction, growth_speed)
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.services.server.build.ladder_builder')
   assert(type(C) == 'table', 'LadderBuilder missing')
   assert(rawget(C, '_aoc_v573') == nil, 'already patched')
   _pin(rawget(C, 'grow_ladder'), 'grow_ladder')
   _pin(rawget(C, 'is_ladder_finished'), 'is_ladder_finished')
   V573._wrap(C)
end

function V573.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v573_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   -- Default ON since 2026-10-09 (C-720: fix 4/0 cells_fix_20261004_105712, control 4/0; G1051 struck the per-ID pair).
   if radiant.util.get_config('v573_fix', true) == false then
      log:always('PATCH v573_fix SKIPPED (kill switch mods.aoc.v573_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v573_fix %s', ok and 'INSTALLED (a contiguous 1x1 ladder column picks its next rung from bounds/area instead of rescanning built rungs; holes, two ends and odd shapes keep the scan; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v573', _c) end)
   end
end

return V573
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 17308d2a
