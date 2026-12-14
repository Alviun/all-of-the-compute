--[[
   V-609 A titanstorm wave keeps its saved travel vector (gate v609_fix, default ON; kill switch
   mods.aoc.v609_fix=false; server, MPGate first).

   TitanstormWave:_apply_wavicle_damage (titanstorm_wave.lua:176-193) takes self._sv._total_displacement by reference
   and normalizes it in place (:177-178; Point3:normalize writes its receiver, G936). After the first update the saved
   start-to-end vector has length 1: the next step of _update (:75) adds 1.6 instead of 1.6/|D| to t, the centre
   (:94, :122) lags one step behind the designed path, and the shortened vector is what the save keeps.

   Fix: the pinned original runs unchanged -- its damage pass uses the normalized direction as before -- and when it
   returns, the three components it shortened are written back into the same Point3. G936 asked for a replica
   normalizing a copy; the replica needs the file-local WAVICLE_SPACING, which cannot be read in the game, so the
   vector is put back after the call instead: the damage pass and the saved vector come out the same as the
   replica's. The object in _sv is never replaced, so the vector is saved by the route stock saves it. If the original
   throws, the vector stays as stock leaves it. A missing, zero or non-finite vector, or a Point3 whose
   normalize/copy/write contract differs, runs the original alone. A vector already shortened by an earlier session
   cannot be restored.

   One bounded receipt when a wave that is not a cell's kept a vector the original had shortened. A cell's wave (the
   cell's own calls, or a wave saved with the cell's marker) is booked in cell_kept.
]]

local MPGate = require 'lib.mp_gate'

local V609 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v609'))
local _installed = false
local _c = { calls = 0, kept = 0, cell_kept = 0, stock = 0, mp = 0, delivered = 0 }
V609.counters = _c
-- Raised by a cell around its own calls.
V609._cell_active = false

local CLASS = 'stonehearth.data.weather.titanstorm.titanstorm_wave'
local PIN = { 'stonehearth/data/weather/titanstorm/titanstorm_wave.lua', 176, 193, '6a3d5b96:1208' }

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- G936's local capability check on Point3 values of its own: an alias normalizes its receiver, a copy does not share
-- it, and the three components can be written back exactly.
function V609._point3_contract(Point3)
   local p = Point3(3, 0, 4)
   local alias = p
   alias:normalize()
   if math.abs(p.x - 0.6) > 1e-9 or math.abs(p.z - 0.8) > 1e-9 or math.abs(p:length() - 1) > 1e-9 then return false end
   local q = Point3(p)
   q.x = q.x + 1
   if math.abs(p.x - 0.6) > 1e-9 then return false end
   p.x, p.y, p.z = 30, 0.5, 40
   return p.x == 30 and p.y == 0.5 and p.z == 40 and math.abs(p:length() - math.sqrt(2500.25)) <= 1e-9
end

local function _finite_nonzero(v)
   if not v then return false end
   local ok, l = pcall(function() return v:length() end)
   return ok and l == l and l > 0 and l < math.huge
end

function V609._wrap(orig)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      local d = self._sv._total_displacement
      if not _finite_nonzero(d) then
         _c.stock = _c.stock + 1
         return orig(self, ...)
      end
      _c.calls = _c.calls + 1
      local x, y, z = d.x, d.y, d.z
      local r = { orig(self, ...) }
      -- the original normalized the saved vector in place (:177-178); put the travel vector back into it
      if rawequal(self._sv._total_displacement, d) and (d.x ~= x or d.y ~= y or d.z ~= z) then
         d.x, d.y, d.z = x, y, z
         local len = math.sqrt(x * x + y * y + z * z)
         if math.abs(len - 1) > 1e-9 then
            if V609._cell_active or self._sv._aoc_v609_cell == true then
               _c.cell_kept = _c.cell_kept + 1
            else
               _c.kept = _c.kept + 1
               if _c.delivered == 0 then
                  _c.delivered = 1
                  log:always('V609 DELIVERED #1 a titanstorm wave kept its travel vector (length %.1f) through its damage pass', len)
               end
            end
         end
      end
      return unpack(r)
   end
end

function V609._install(Wave, Point3)
   assert(type(Wave) == 'table', 'TitanstormWave class missing')
   assert(rawget(Wave, '_aoc_v609') == nil, 'already patched')
   local dmg = rawget(Wave, '_apply_wavicle_damage')
   local ok, why = _matches(dmg, PIN)
   assert(ok, '_apply_wavicle_damage is not the pinned stock body: ' .. tostring(why))
   assert(V609._point3_contract(Point3), 'Point3 normalize/copy/write contract differs')
   Wave._aoc_v609 = true
   Wave._apply_wavicle_damage = V609._wrap(dmg)
end

function V609.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v609_fix', true) ~= true then
      log:always('PATCH v609_fix SKIPPED (kill switch mods.aoc.v609_fix=false)')
      return
   end
   local ok, err = pcall(function() V609._install(radiant.mods.require(CLASS), _radiant.csg.Point3) end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v609', _c) end)
   end
   log:always('PATCH v609_fix %s', ok and 'INSTALLED (a titanstorm wave keeps its saved travel vector through its damage pass)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V609
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 36df3926
