--[[
   V-812 census (gate v812_census, default OFF; client, read-only). A switch to the build mode makes two frames of about
   155 ms in Ottoman (2026-11-20 capture): Lua under radiant.update is 12-15 % of them against under 1 % normally. The
   renderer service sends stonehearth:ui_mode_changed with trigger_async, so every listener runs in the next client
   update. This times each listener class's _on_ui_mode_changed (the method the listeners registered) with the host's
   microsecond clock (lib.host_clock): calls, total and largest per class. Pass-through: the original runs with its
   arguments and its results are returned unchanged; an error in it propagates and that call is not booked. Installed
   last on the client, so it wraps the effective methods. Nothing is written to game or render state.
]]

local V812 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v812census'))
local _installed = false

local CLASSES = {
   { 'stonehearth.renderers.zone_renderer', 'zone' },
   { 'stonehearth.renderers.construction_data.construction_data_renderer', 'construction_data' },
   { 'stonehearth.services.client.renderer.construction_render_tracker', 'construction_tracker' },
   { 'stonehearth.renderers.mining_zone.mining_zone_renderer', 'mining_zone' },
   { 'stonehearth.services.client.building.building_client_service', 'building_service' },
   { 'stonehearth.renderers.farmer_field.farmer_field_renderer', 'farmer_field' },
   { 'stonehearth_ace.renderers.connection.connection_renderer', 'connection' },
   { 'stonehearth_ace.renderers.fish_trap.fish_trap_renderer', 'fish_trap' },
   { 'stonehearth_ace.renderers.patrol_banner.patrol_banner_renderer', 'patrol_banner' },
   { 'stonehearth_ace.renderers.quest_storage_zone.quest_storage_zone_renderer', 'quest_storage_zone' },
}

local _rec = {}
V812.wrapped = {}

local function _pack(...) return { n = select('#', ...), ... } end

function V812.reset()
   for _, r in pairs(_rec) do r.calls, r.us, r.max = 0, 0, 0 end
end

function V812.snapshot()
   local out = {}
   for label, r in pairs(_rec) do out[label] = { calls = r.calls, us = r.us, max = r.max } end
   return out
end

local function _wrap(path, label, HC)
   local ok, cls = pcall(radiant.mods.require, path)
   if not ok or type(cls) ~= 'table' then return 'missing' end
   local orig = cls._on_ui_mode_changed
   if type(orig) ~= 'function' then return 'no method' end
   if rawget(cls, '_aoc812') then return 'already' end
   local r = { calls = 0, us = 0, max = 0 }
   _rec[label] = r
   cls._aoc812 = true
   cls._on_ui_mode_changed = function(self, ...)
      local t0 = HC.now_us()
      local res = _pack(orig(self, ...))
      local d = t0 and HC.elapsed_us(t0)
      if d then
         r.calls = r.calls + 1
         r.us = r.us + d
         if d > r.max then r.max = d end
      end
      return unpack(res, 1, res.n)
   end
   V812.wrapped[#V812.wrapped + 1] = label
   return 'wrapped'
end

function V812.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v812_census', false) ~= true then
      log:always('PATCH v812_census SKIPPED (gate off)')
      return
   end
   local HC = require 'lib.host_clock'
   if not HC.certify() then
      log:always('PATCH v812_census SKIPPED (host clock: %s)', tostring(HC.reason()))
      return
   end
   local states = {}
   for _, c in ipairs(CLASSES) do
      local okw, st = pcall(_wrap, c[1], c[2], HC)
      states[#states + 1] = c[2] .. '=' .. (okw and st or ('err:' .. tostring(st)))
   end
   log:always('PATCH v812_census INSTALLED (ui mode listener timing per class, clock step %s us: %s)', tostring(HC.resolution_us()), table.concat(states, ' '))
end

return V812
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e3f1a4a0
