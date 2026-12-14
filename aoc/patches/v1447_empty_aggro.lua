--[[
   V-1447 A fighter or animal whose aggro table is empty skips the lookup when an entity enters or leaves its sight
   (gate v1447_fix, default on; kill switch mods.aoc.v1447_fix=false; server; MPGate first).

   FindTargetObserver:_on_sensor_contents_changed (ACE's ai/observers/find_target_observer.lua:397-406, the game's
   :217-226) runs for every entity that enters or leaves the sight sensor: it looks the entity up by id and asks the
   aggro table whether it holds it, and does something only when it does. TargetTable:contains is get_value ~= nil
   (target_table.lua:72-83,121-124), which only reads, so with no entry at all the answer is no for every entity;
   Codex G-1382 found 153 of 159 aggro tables empty in one save and 78 of 85 in another.

   Fix: when the observer's aggro table is the game's TargetTable (its contains and get_value are the pinned ones) and
   its saved targets are empty, the call returns at once, as the game's would after its lookups. Any other table,
   owner or state runs the game's method. Only the game's and ACE's own method (span and body hash) is wrapped.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1447'))
local _installed = false
local _c = { calls = 0, skipped = 0, passed = 0, mp = 0, delivered = 0, cell_skipped = 0 }
V.counters = _c
V._cell_active = false
V.PINS = {
   observer = { { 'find_target_observer.lua', 397, 406, 'd98f4940:419' },    -- ACE 0.9.6.21b and 0.9.6.22
                { 'find_target_observer.lua', 217, 226, '42956e9d:419' } },  -- the game's own, without ACE
   contains = { { 'target_table.lua', 121, 124, '10a35809:195' } },
   get_value = { { 'target_table.lua', 72, 83, '52b09fd3:360' } },
}

function V._pinned(fn, pins)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   for _, p in ipairs(pins) do
      if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

function V._wrap(old, TT)
   local contains, get_value = TT.contains, TT.get_value
   return function(self, id, target)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, id, target)
      end
      _c.calls = _c.calls + 1
      local t = self._aggro_table
      if t ~= nil and t.contains == contains and t.get_value == get_value then
         local sv = t._sv
         local targets = sv and sv.targets
         if type(targets) == 'table' and next(targets) == nil then
            if V._cell_active then
               _c.cell_skipped = _c.cell_skipped + 1
            else
               _c.skipped = _c.skipped + 1
               if _c.delivered == 0 then
                  _c.delivered = 1
                  pcall(function() log:always('V1447 DELIVERED #1 a sight change with an empty aggro table skipped its lookup') end)
               end
            end
            return
         end
      end
      _c.passed = _c.passed + 1
      return old(self, id, target)
   end
end

-- exposed for the offline test
function V._install(FT, TT)
   assert(type(FT) == 'table' and type(TT) == 'table', 'FindTargetObserver or TargetTable missing')
   assert(rawget(FT, '_aoc_v1447_installed') == nil, 'already patched')
   local ok, why = V._pinned(FT._on_sensor_contents_changed, V.PINS.observer)
   assert(ok, '_on_sensor_contents_changed is not the pinned body: ' .. tostring(why))
   ok, why = V._pinned(TT.contains, V.PINS.contains)
   assert(ok, 'TargetTable.contains is not the pinned body: ' .. tostring(why))
   ok, why = V._pinned(TT.get_value, V.PINS.get_value)
   assert(ok, 'TargetTable.get_value is not the pinned body: ' .. tostring(why))
   rawset(FT, '_aoc_v1447_installed', true)
   FT._on_sensor_contents_changed = V._wrap(FT._on_sensor_contents_changed, TT)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1447_fix', true) == false then
      log:always('PATCH v1447_fix SKIPPED (kill switch mods.aoc.v1447_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.ai.observers.find_target_observer'),
                 radiant.mods.require('stonehearth.components.target_tables.target_table'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1447', _c) end) end
   log:always('PATCH v1447_fix %s', ok and 'INSTALLED (a sight change with an empty aggro table skips its lookup)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file aa9de053
