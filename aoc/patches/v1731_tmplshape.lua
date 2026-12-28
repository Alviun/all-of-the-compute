--[[
   V-1731 A house template held under the mouse asks the engine with its shape merged once (gate v1731_fix, default on;
   kill switch mods.aoc.v1731_fix=false; client).

   TempBuilding:finish (temp_building.lua 55-133, or LostEms' copy of it) adds every part of the template to
   self._region. The parts carry their colours as tags, so the boxes never merge: a great hall is 1 314 boxes where 174
   hold the same points. The template tool asks the engine with that region up to 11 times for every square the mouse
   moves over something solid (ace_template_placement_tool.lua 201-229).

   Fix: after the game's own finish the region's tag is cleared and the region is optimized, the same two calls finish
   makes for each part's own collision shape. The points are the same; self._bounds was taken before and is not touched.
   Nothing reads the region's tags or the order of its boxes: its only readers are the two fine checks
   (template_placement_tool.lua 141, ace_template_placement_tool.lua 215).

   Install after V-520, which accepts finish only as the pinned body.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1731'))
local _installed = false
local _c = { finishes = 0, before = 0, after = 0, errors = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V._deps = { body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end }
V.PINS = {
   { 'components/building2/temp_building.lua', 55, 133, 'c6d396d1:4599' },
   { 'lostems/monkey_patches/lostems_temp_building.lua', 14, 103, 'd379aa2f:4963' },
}

local function pinned(fn)
   assert(type(fn) == 'function', 'finish missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   for _, p in ipairs(V.PINS) do
      if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return p[1] end
   end
   error('finish is not a pinned body: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h), 0)
end

local function merge(region)
   _c.before = _c.before + region:get_num_rects()
   region:set_tag(0)
   region:optimize('aoc template shape')
   _c.after = _c.after + region:get_num_rects()
end

function V._wrap(TB)
   assert(type(TB) == 'table', 'TempBuilding class missing')
   assert(rawget(TB, '_aoc_v1731') == nil, 'already patched')
   local old = rawget(TB, 'finish')
   V._which = pinned(old)
   TB._aoc_v1731 = true
   TB.finish = function(self, ...)
      old(self, ...)
      _c.finishes = _c.finishes + 1
      -- a shape that was not merged is the game's own: the answers are the same, only slower
      local ok, err = pcall(merge, self._region)
      if not ok then
         _c.errors = _c.errors + 1
         if _c.errors <= 3 then log:always('V1731 a template keeps its own shape: %s', tostring(err)) end
      elseif _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         log:always('V1731 DELIVERED #1 a house template is held with its shape merged (%d boxes instead of %d)', _c.after, _c.before)
      end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1731_fix', true) == false then
      log:always('PATCH v1731_fix SKIPPED (kill switch mods.aoc.v1731_fix=false)')
      return
   end
   local ok, err = pcall(function() V._wrap(radiant.mods.require('stonehearth.components.building2.temp_building')) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1731', _c) end) end
   log:always('PATCH v1731_fix %s', ok and ('INSTALLED (a held house template asks with its shape merged once; body ' .. tostring(V._which) .. ')')
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a221f801
