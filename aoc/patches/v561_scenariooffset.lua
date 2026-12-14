--[[
   V-561 (P7; blue contract 2026-09-11 with gameplay pre-GO for intentionally changed scenario sites; default
   ON since 2026-10-02 after its fix/control cells (C-720 rule 1); kill switch mods.aoc.v561_fix=false): SurfaceScenarioSelector._is_suitable_habitat
   (surface_scenario_selector.lua:129-147) walks the footprint with Array2D.visit_block (array_2D.lua:238-252), whose
   callback receives 1-based sub_i/sub_j, but asks _is_occupied_size_above about i + sub_i, j + sub_j: one cell
   diagonally past the occupied cell it inspects. A footprint can then be accepted over a large occupied patch (the
   flood starts beside it) or rejected because of a patch outside the footprint.

   Fix: the reviewed caller body with the sole arithmetic change i + sub_i - 1, j + sub_j - 1 (the inspected cell).
   Array2D, the flood threshold, R194's memoized _is_occupied_size_above (still reached through self), the RNG calls,
   the valid-site traversal, allow_nonflat and the placement pipeline are untouched. The corrected candidate list can
   change which site world generation's RNG picks; no seed parity is claimed. MPGate.latched() first -> stock body.
   Both bodies are pinned (span + string.dump hash); a foreign caller wrapper keeps the stock behaviour (SKIPPED).

   Receipt: until the first changed verdict, an occupied-overwrite call also evaluates the captured stock body (pure
   reads) for comparison; one bounded `V561 DELIVERED #1` when they differ, after which no comparison runs. Calls under
   V561._cell_active (the fix/control cell) never compare and never consume the receipt.
]]

local MPGate = require 'lib.mp_gate'

local V561 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v561'))
local _installed = false
local _c = { calls = 0, cell_calls = 0, compared = 0, delivered = 0, compare_err = 0, delegated_mp = 0 }
V561.counters = _c
V561._cell_active = false
V561.orig = nil

local PINS = {
   suitable = { 'surface_scenario_selector.lua', 129, 147, 'bdd0e62c:1006' },
   visit_block = { 'array_2D.lua', 238, 252, 'aa3de886:705' },
}

-- stock surface_scenario_selector.lua:129-147; the only change is the queried cell (visit_block's sub_i/sub_j are 1-based)
function V561._fixed(self, habitat_map, habitat_types, i, j, width, length, overwrite_occupied_size)
   local is_suitable_habitat = true

   habitat_map:visit_block(i, j, width, length, function(value, sub_i, sub_j)
         if not habitat_types[value] then
            if value == 'occupied' and overwrite_occupied_size and overwrite_occupied_size > 1 then
               if self:_is_occupied_size_above(habitat_map, i + sub_i - 1, j + sub_j - 1, overwrite_occupied_size) then
                  is_suitable_habitat = false
                  return true  -- terminate iteration
               end
               return nil
            end
            is_suitable_habitat = false
            return true  -- terminate iteration
         end
      end)

   return is_suitable_habitat
end

function V561._wrap(SSS)
   assert(type(SSS) == 'table', 'SurfaceScenarioSelector missing')
   assert(rawget(SSS, '_aoc_v561') == nil, 'already patched')
   local old = rawget(SSS, '_is_suitable_habitat')
   assert(type(old) == 'function', '_is_suitable_habitat missing')
   V561.orig = old
   SSS._aoc_v561 = true
   SSS._is_suitable_habitat = function(self, habitat_map, habitat_types, i, j, width, length, overwrite_occupied_size)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, habitat_map, habitat_types, i, j, width, length, overwrite_occupied_size)
      end
      local r = V561._fixed(self, habitat_map, habitat_types, i, j, width, length, overwrite_occupied_size)
      if V561._cell_active then
         _c.cell_calls = _c.cell_calls + 1
      else
         _c.calls = _c.calls + 1
         if _c.delivered == 0 and overwrite_occupied_size and overwrite_occupied_size > 1 then
            _c.compared = _c.compared + 1
            -- V301-EXEMPT: comparison only; the returned verdict is the fixed one already computed, a fault here only
            -- withholds the receipt and is counted.
            local ok, s = pcall(old, self, habitat_map, habitat_types, i, j, width, length, overwrite_occupied_size)
            if not ok then
               _c.compare_err = _c.compare_err + 1
            elseif s ~= r then
               _c.delivered = 1
               log:always('V561 DELIVERED #1 scenario footprint at (%s,%s) %dx%d (overwrite_occupied_size %s) %s: the occupied query now inspects the visited cell',
                  tostring(i), tostring(j), tonumber(width) or -1, tonumber(length) or -1, tostring(overwrite_occupied_size),
                  r and 'accepted instead of rejected' or 'rejected instead of accepted')
            end
         end
      end
      return r
   end
end

function V561.body_hash(fn)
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

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. '.lua'
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V561.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local function _install()
   local SSS = radiant.mods.require('stonehearth.services.server.world_generation.surface_scenario_selector')
   local Array2D = radiant.mods.require('stonehearth.services.server.world_generation.array_2D')
   assert(type(SSS) == 'table' and type(Array2D) == 'table', 'selector or Array2D missing')
   assert(rawget(SSS, '_aoc_v561') == nil, 'already patched')
   _pin(rawget(SSS, '_is_suitable_habitat'), 'suitable')
   _pin(Array2D.visit_block, 'visit_block')
   V561._wrap(SSS)
end

function V561.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v561_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v561_fix', true) == false then
      log:always('PATCH v561_fix SKIPPED (kill switch mods.aoc.v561_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v561_fix %s', ok and 'INSTALLED (surface scenario occupied-overwrite query inspects the visited cell; after V194; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v561', _c) end)
   end
end

return V561
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5e573f74
