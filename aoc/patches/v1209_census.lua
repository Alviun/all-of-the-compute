--[[
   V-1209 census (gate v1209_census, default off; cells only; observation, no behaviour change).

   Server: how often a stockpile marks its data because an item came or went or its filter changed, and how many entries
   its remoted stocked_items map held at that moment (stockpile_component.lua:299-300, :328-329, :125-126; ACE's
   _add_item_to_stock ace_stockpile_component.lua:17-43); outermost pass-through wrappers on the live class, counted after
   the call. Also counts entity removals in the world (radiant:entity:pre_destroy), the rate V-1208 is weighed against.

   Client: every StockpileRenderer:_update (stockpile_renderer.lua:33-37) timed, and whether its zone kept its ground node
   (V-120's set_size gate, v120_client.lua:45-55, skips the rebuild for an unchanged size); a summary row every 10 s.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1209'))

local _installed = false
local _c = { marks = 0, entries = 0, max_entries = 0, adds = 0, removes = 0, filters = 0, err = 0, destroys = 0 }
V.counters = _c
local _k = { updates = 0, wall_us = 0, max_us = 0, kept = 0, rebuilt = 0 }
V.client = _k

V._deps = {
   now_us = function() return require('lib.clock_us').now_us() end,
}

local function _count(self)
   local n = 0
   for _ in pairs(self._sv.stocked_items or {}) do n = n + 1 end
   return n
end

local function _wrap(SP, name, key)
   local inner = SP[name]
   assert(type(inner) == 'function', name .. ' missing')
   SP[name] = function(self, ...)
      local r = inner(self, ...)
      local ok, n = pcall(_count, self)
      if ok then
         _c.marks = _c.marks + 1
         _c[key] = _c[key] + 1
         _c.entries = _c.entries + n
         if n > _c.max_entries then _c.max_entries = n end
      else
         _c.err = _c.err + 1
      end
      return r
   end
end

function V.install_on(SP)
   assert(type(SP) == 'table' and rawget(SP, '_aoc_v1209_census') == nil, 'class missing or already counted')
   rawset(SP, '_aoc_v1209_census', true)
   _wrap(SP, '_add_item_to_stock', 'adds')
   _wrap(SP, '_remove_item_from_stock', 'removes')
   _wrap(SP, '_on_filter_changed', 'filters')
end

-- SR: the StockpileRenderer class
function V.install_client(SR)
   assert(type(SR) == 'table' and rawget(SR, '_aoc_v1209_census') == nil, 'renderer missing or already counted')
   local inner = SR._update
   assert(type(inner) == 'function', '_update missing')
   rawset(SR, '_aoc_v1209_census', true)
   SR._update = function(self, ...)
      local zr = rawget(self, '_zone_renderer')
      local g0 = zr and zr._ground_node
      local t0 = V._deps.now_us()
      local r = inner(self, ...)
      local dt = V._deps.now_us() - t0
      _k.updates = _k.updates + 1
      _k.wall_us = _k.wall_us + dt
      if dt > _k.max_us then _k.max_us = dt end
      if g0 ~= nil and rawequal(g0, zr and zr._ground_node) then _k.kept = _k.kept + 1 else _k.rebuilt = _k.rebuilt + 1 end
      return r
   end
end

function V.client_text()
   return string.format('updates=%d wall_us=%d max_us=%d kept=%d rebuilt=%d', _k.updates, _k.wall_us, _k.max_us, _k.kept, _k.rebuilt)
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V.install(ctx)
   if _installed or (ctx ~= 'server' and ctx ~= 'client') then return end
   _installed = true
   if radiant.util.get_config('v1209_census', false) ~= true then return end
   if ctx == 'server' then
      local ok, err = pcall(function()
         V.install_on(radiant.mods.require('stonehearth.components.stockpile.stockpile_component'))
         -- entity removals per second in the world; one listener, the same in both legs
         radiant.events.listen(radiant, 'radiant:entity:pre_destroy', function() _c.destroys = _c.destroys + 1 end)
      end)
      log:always('V1209CENSUS %s', ok and 'ARMED' or ('FAILED ' .. tostring(err)))
   else
      local ok, err = pcall(function()
         V.install_client(radiant.mods.require('stonehearth.renderers.stockpile.stockpile_renderer'))
         radiant.set_realtime_interval('aoc v1209 client census', 10000, function()
            log:always('V1209CLIENT SUMMARY %s', V.client_text())
         end)
      end)
      log:always('V1209CLIENT %s', ok and 'ARMED' or ('FAILED ' .. tostring(err)))
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f4f66767
