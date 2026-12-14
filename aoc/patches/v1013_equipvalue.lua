--[[
   V-1013 + V-1015 (gate v1013_fix, default on; kill switch false; server, ACE only): an equipment piece's value is
   worked out with the current season read once and the item's quality read once.

   ACE's get_value (ace_equipment_piece_component.lua:60-92) adds every conditional value through
   _get_conditional_value (:94-103), which asks the seasons service for the current season once per seasonal entry
   (V-1013), and then calls the quality component's get_quality twice (V-1015). Equipment values are compared whenever
   a hearthling looks for an upgrade. The replica reads the season at most once per call and the quality once, while
   all three of those bodies are the pinned ones (ACE's _get_conditional_value, the seasons service's
   get_current_season, a plain _sv read in ACE's own service file since 0.9.6.23, and the base game's get_quality,
   item_quality_component.lua:47-50); otherwise the original
   calls run. Every entry still adds its value, 0 included, in the same pairs order, so the float sum is the same.
   Offline on the real files: 6 000 valuations bit-identical (tools/tests/v1013_equipvalue.test.lua). Guard outside the
   pinned bodies; multiplayer latch first. Installed on the live class ACE patched (radiant.mods.require of the base
   component); V-131 pins is_upgrade_for, which calls get_value through self, so it is unaffected.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1013'))

local _installed = false
local _c = { calls = 0, fast = 0, passed = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN_VALUE = { 'stonehearth_ace/monkey_patches/ace_equipment_piece_component.lua', 60, 92, 'c5e1e1cd:1733' }
V.PIN_COND = { 'stonehearth_ace/monkey_patches/ace_equipment_piece_component.lua', 94, 103, 'e112d5c5:394' }
-- ACE 0.9.6.23 ships the seasons service as its own file; the getter is the same plain _sv read
V.PIN_SEASON = { 'stonehearth_ace/services/server/seasons/seasons_service.lua', 54, 56, '9ea6e8c7:126' }
V.PIN_QUALITY = { 'stonehearth/components/item_quality/item_quality_component.lua', 47, 50, 'f6195829:298' }

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   seasons = function() return stonehearth.seasons end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- the base getters the replica may stand in for, bound at install
local _cond, _season, _quality = nil, nil, nil

function V.wrap(orig, mult_of)
   return function(self, job_component)
      if MPGate.latched() then
         return orig(self, job_component)
      end
      _c.calls = _c.calls + 1
      local seasons = V._deps.seasons()
      if self._get_conditional_value ~= _cond or type(seasons) ~= 'table' or seasons.get_current_season ~= _season then
         _c.passed = _c.passed + 1
         return orig(self, job_component)
      end
      _c.fast = _c.fast + 1
      -- ACE get_value with the season read at most once and the quality read once (same order, same sums)
      local value = self:get_ilevel()
      if value < 0 and not self:get_can_unequip() then
         return nil
      end
      local season, season_read = nil, false
      for condition_type, conditional_values in pairs(self._json.conditional_values or {}) do
         for condition, conditional_value in pairs(conditional_values) do
            local add = 0
            if condition_type == 'season' then
               if not season_read then
                  season, season_read = seasons:get_current_season(), true
               end
               if season and condition == season.id then
                  add = conditional_value
               end
            end
            value = value + add
         end
      end
      local equipment_types = self:_get_equipment_types()
      local job_equip_prefs = job_component and job_component:get_equipment_preferences()
      if job_equip_prefs then
         for _, pref_type in ipairs(job_equip_prefs.types) do
            if equipment_types[pref_type] then
               value = value * (job_equip_prefs.multiplier or mult_of())
               break
            end
         end
      end
      local iq_comp = self._entity:get_component('stonehearth:item_quality')
      if iq_comp and iq_comp.get_quality == _quality then
         local quality = iq_comp:get_quality()
         if type(quality) == 'number' then
            value = value + (quality * 0.1)
         end
      elseif iq_comp and type(iq_comp:get_quality()) == 'number' then
         value = value + (iq_comp:get_quality() * 0.1)
      end
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1013 DELIVERED #1 an equipment value was worked out with one season and one quality read') end)
      end
      return value
   end
end

-- C: the live equipment piece class (ACE's methods on it); SS: the seasons service class; IQ: the item quality class
function V.install_on(C, SS, IQ)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1013') == nil, 'class missing or already patched')
   local ok, why = _pinned(C.get_value, V.PIN_VALUE)
   assert(ok, 'get_value is not the pinned ACE body: ' .. tostring(why))
   ok, why = _pinned(C._get_conditional_value, V.PIN_COND)
   assert(ok, '_get_conditional_value is not the pinned ACE body: ' .. tostring(why))
   ok, why = _pinned(type(SS) == 'table' and SS.get_current_season or nil, V.PIN_SEASON)
   assert(ok, 'get_current_season is not the pinned body: ' .. tostring(why))
   ok, why = _pinned(type(IQ) == 'table' and IQ.get_quality or nil, V.PIN_QUALITY)
   assert(ok, 'get_quality is not the pinned base body: ' .. tostring(why))
   _cond, _season, _quality = C._get_conditional_value, SS.get_current_season, IQ.get_quality
   rawset(C, '_aoc_v1013', true)
   -- ACE keeps EQUIPMENT_PREFERENCE_MULTIPLIER (10) on its own mixin table; the live class does not carry it
   C.get_value = V.wrap(C.get_value, function() return C.EQUIPMENT_PREFERENCE_MULTIPLIER or 10 end)
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   _cond, _season, _quality = nil, nil, nil
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1013_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1013_fix', true) == false then
      log:always('PATCH v1013_fix SKIPPED (kill switch mods.aoc.v1013_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V.install_on(radiant.mods.require('stonehearth.components.equipment_piece.equipment_piece_component'),
                   radiant.mods.require('stonehearth.services.server.seasons.seasons_service'),
                   radiant.mods.require('stonehearth.components.item_quality.item_quality_component'))
   end)
   if ok then
      log:always('PATCH v1013_fix INSTALLED (equipment value: one season read and one quality read per valuation)')
   else
      log:always('PATCH v1013_fix SKIPPED err=%s', tostring(err))
   end
   pcall(function() require('lib.perf_counters').register('v1013', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9d9e6037
