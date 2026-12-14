--[[
   V-613 (P7; gate v613_fix, default ON since its fix/control cells (G1012 3/0, C-720; G1051 struck the pair);
   kill switch mods.aoc.v613_fix=false; SP-only via
   lib.mp_gate): ACE ShepherdPastureComponent:_spawn_grass (monkey_patches/ace_shepherd_pasture_component.lua:622-678)
   scans every footprint voxel through _find_grass_spawn_points (:523-538, size.x*size.z get_block_kind_at) before the
   existing grass caps the count at :637-643 (count = min(count, 0.25*sqrt(#spawn_locations) - #grass)). Since
   #spawn_locations <= size.x*size.z, whenever 0.25*sqrt(size.x*size.z) - #grass < 1 the original cannot spawn and
   returns at :641-642 -- without re-arming its timer -- after a full scan (2500 terrain queries for 50x50).

   Fix: a wrapper. MPGate first, then supplied spawn_locations, go to the original. It computes count with the
   original's expression (count < 1 -> original), accepts only positive integer dimensions 1..50, queries
   _find_all_grass ONCE, and returns nil only when that upper bound proves the cap; otherwise the original runs with
   its original arguments (and queries again: the documented cost of an uncapped call). The capped return re-arms no
   timer, exactly like the original's; no saved state, cache or RNG change; a query error propagates.

   Receipt: one bounded `V613 DELIVERED #1` the first time a real (non-cell) call skipped the scan.
]]

local MPGate = require 'lib.mp_gate'

local V613 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v613'))
local _installed = false
local _c = { calls = 0, skipped = 0, cell_skipped = 0, passed = 0, delegated_mp = 0, delivered = 0 }
V613.counters = _c
V613._cell_active = false
V613.orig = nil

local ACE = 'monkey_patches/ace_shepherd_pasture_component.lua'
local STOCK = 'components/shepherd_pasture/shepherd_pasture_component.lua'
local PINS = {
   spawn_grass = { ACE, 622, 678, '4694fb05:2080' },
   spawn_points = { ACE, 523, 538, '6d039408:926' },
   get_size = { STOCK, 161, 163, 'e03ececf:116' },
   get_num_animals = { STOCK, 218, 220, '32d91811:124' },
}
-- _find_all_grass: ACE's body or R250's wrapper (aoc/patches/v250_pasture.lua), each pinned
local FIND_ALL = {
   { 'monkey_patches/ace_shepherd_pasture_component.lua', 134, 146, '3dfbf540:989' },
   { 'patches/v250_pasture.lua', 32, 46, '4b010acf:1117' },
}
V613.PINS, V613.FIND_ALL = PINS, FIND_ALL

function V613.body_hash(fn)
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

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower(), d.linedefined, d.lastlinedefined
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false end
   local src, a, b = _src(fn)
   return src:sub(-#p[1]) == p[1] and a == p[2] and b == p[3] and V613.body_hash(fn) == p[4]
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local src, a, b = _src(fn)
   assert(src:sub(-#p[1]) == p[1] and a == p[2] and b == p[3], name .. ' drifted: ' .. src .. ':' .. tostring(a) .. '-' .. tostring(b))
   local h, why = V613.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local function _known_find_all(fn)
   for _, p in ipairs(FIND_ALL) do
      if _matches(fn, p) then return true end
   end
   return false
end

local function _dim(v)
   return type(v) == 'number' and v >= 1 and v <= 50 and v == math.floor(v)
end

local FIND_ALL_FN = nil   -- the live _find_all_grass certified at install (ACE's or R250's)

function V613._wrap(C)
   local old = rawget(C, '_spawn_grass')
   V613.orig = old
   C._aoc_v613 = true
   C._spawn_grass = function(self, count, spawn_locations, ...)
      if MPGate.latched_for('v613_fix') then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, count, spawn_locations, ...)
      end
      _c.calls = _c.calls + 1
      if spawn_locations ~= nil then
         _c.passed = _c.passed + 1
         return old(self, count, spawn_locations, ...)
      end
      local effective = count
      if not effective then
         effective = math.ceil(math.sqrt(self:get_num_animals()))
      end
      local size = self:get_size()
      local size_ok = (type(size) == 'table' or type(size) == 'userdata') and _dim(size.x) and _dim(size.z)
      if type(effective) ~= 'number' or effective < 1 or not size_ok or self._find_all_grass ~= FIND_ALL_FN then
         _c.passed = _c.passed + 1
         return old(self, count, spawn_locations, ...)
      end
      local grass = self:_find_all_grass()
      if 0.25 * math.sqrt(size.x * size.z) - radiant.size(grass) < 1 then
         -- the original's count is at most this bound: it would return at :641-642 after its scan
         if V613._cell_active then
            _c.cell_skipped = _c.cell_skipped + 1
         else
            _c.skipped = _c.skipped + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V613 DELIVERED #1 a capped %dx%d pasture skipped its %d-voxel grass scan', size.x, size.z, size.x * size.z)
            end
         end
         return
      end
      _c.passed = _c.passed + 1
      return old(self, count, spawn_locations, ...)
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')
   assert(type(C) == 'table', 'ShepherdPastureComponent missing')
   assert(rawget(C, '_aoc_v613') == nil, 'already patched')
   _pin(rawget(C, '_spawn_grass'), 'spawn_grass')
   _pin(rawget(C, '_find_grass_spawn_points'), 'spawn_points')
   _pin(C.get_size, 'get_size')
   _pin(C.get_num_animals, 'get_num_animals')
   local find_all = rawget(C, '_find_all_grass')
   assert(_known_find_all(find_all), '_find_all_grass is neither ACE nor R250: ' .. table.concat({ _src(find_all) }, ':'))
   FIND_ALL_FN = find_all
   V613._wrap(C)
end

function V613.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v613_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v613_fix', true) == false then
      log:always('PATCH v613_fix SKIPPED (kill switch mods.aoc.v613_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v613_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v613_fix %s', ok and 'INSTALLED (a pasture whose grass already reaches the area bound skips its voxel scan; capped return and timer stock; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v613', _c) end)
   end
end

return V613
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a1957434
