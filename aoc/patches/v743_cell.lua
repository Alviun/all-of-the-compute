--[[
   V-743 client cell (route aoc:drive_v743, client endpoint, via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). The page flips show_hearthling_paths through the settings screen's own pair
   (radiant:set_config + stonehearth:on_client_config_changed); this side only observes:
     setup  records every PathfinderRenderer that renders (a weak-key set filled by a pass-through observer on the
            class's current _update_shape, the V-191 ledger wrapper; removed again by 'state')
     state  per observed renderer: whether it carries the historical self._sperf_led table and how many per-generation
            marker keys it holds; the ledger's module-private marker table (V-743 fix): entries and how many of them
            name the current generation; the ledger counters and its latched v743 flag
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v743_cell'))
local _seen = setmetatable({}, { __mode = 'k' })
local _obs = nil

local function _PR()
   local PR = radiant.mods.require('stonehearth.renderers.pathfinder.pathfinder_renderer')
   assert(type(PR) == 'table', 'PathfinderRenderer missing')
   return PR
end

local function _ledger()
   local L = require 'patches.v191_ledger'
   assert(type(L) == 'table' and type(L.counters) == 'table', 'v191_ledger missing')
   return L
end

function CELL.setup()
   local PR = _PR()
   assert(rawget(PR, '_sperf_v191l') == true, 'the V-191 ledger is not installed')
   assert(_obs == nil, 'already set up')
   local inner = PR._update_shape
   _obs = { inner = inner }
   _obs.fn = function(self, ...)
      _seen[self] = true
      return inner(self, ...)
   end
   PR._update_shape = _obs.fn
   local L = _ledger()
   return { v743 = L.v743 == true and 1 or 0, flips = L.counters.flips }
end

function CELL.state()
   local PR = _PR()
   local L = _ledger()
   local out = { renderers = 0, with_led = 0, led_keys = 0, led_max = 0, markers = 0, markers_current = 0,
                 flips = L.counters.flips, draws = L.counters.draws, empty_turns = L.counters.empty_turns,
                 turns = L.counters.turns, ledger_err = L.counters.err, v743 = L.v743 == true and 1 or 0 }
   for r in pairs(_seen) do
      out.renderers = out.renderers + 1
      local led = rawget(r, '_sperf_led')
      if type(led) == 'table' then
         out.with_led = out.with_led + 1
         local k = 0
         for _ in pairs(led) do k = k + 1 end
         out.led_keys = out.led_keys + k
         if k > out.led_max then out.led_max = k end
      end
   end
   local gen = L.counters.flips
   for _, m in pairs(L._markers) do
      out.markers = out.markers + 1
      if m.draw_gen == gen or m.empty_gen == gen then out.markers_current = out.markers_current + 1 end
   end
   if _obs and PR._update_shape == _obs.fn then
      PR._update_shape = _obs.inner
      out.observer_removed = 1
   else
      out.observer_removed = 0
   end
   _obs = nil
   log:always('V743CELL state renderers=%d with_led=%d led_keys=%d markers=%d current=%d flips=%d draws=%d', out.renderers,
      out.with_led, out.led_keys, out.markers, out.markers_current, out.flips, out.draws)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v743_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9390caf8
