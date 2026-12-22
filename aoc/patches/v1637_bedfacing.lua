--[[
   V-1637 An upgraded bed is checked at the old bed's facing (gate v1637_fix, default on; kill switch
   mods.aoc.v1637_fix=false; server; ACE only; MPGate first).

   ACE's bed upgrades (mixins/beds/tier_1_bed_mixin.json, tier_2_bed_mixin.json) transform the old bed into the uri of
   the bed the worker carries, with destroy_ingredient=false, so transform_lib.transform (lib/transform/transform_lib.lua
   13-377, 0.9.6.23b) reuses the carried bed (transformed_form = ingredient, :76-77) and skips the turn_to(facing) a newly
   created form gets before the fit check (:82). is_standable (:92-103) then tests the new bed at its own facing: a bed
   turned against a wall is refused, the old bed is put back and transform_adjacent hands the new one back to the worker
   (Alviun's report 2026-12-20: the old bed stays, the new one ends up on the floor; Codex G-1556). On success the bed is
   placed at the old facing anyway (:283, :379-384).

   Fix: a wrapper on transform_lib.transform. When ACE will reuse the ingredient (the same uri, destroy_ingredient
   false) and its facing differs from the entity's, the ingredient is turned to the entity's facing before ACE's body,
   as ACE turns a new form, and turned back when the transform is refused or raises. Collisions, real obstacles and every
   other transform are ACE's as before. Pinned on ACE's body; any other body keeps ACE's.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1637'))

local MODULE = 'stonehearth_ace.lib.transform.transform_lib'
V.PIN = { 'stonehearth_ace/lib/transform/transform_lib.lua', 13, 377, 'f35fb69a:14022' }

local _installed = false
local _c = { calls = 0, turned = 0, refused = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.on = false

-- the ingredient ACE will reuse as the transformed form (transform_lib.lua:75-77), else nil
function V._reused(entity, into_uri, options)
   if type(options) ~= 'table' or options.destroy_ingredient ~= false or type(into_uri) ~= 'string' or into_uri == '' then return nil end
   local ing = options.ingredient
   if ing == nil then return nil end
   local ok, same = pcall(function() return ing:is_valid() and entity:is_valid() and ing:get_uri() == into_uri end)
   return (ok and same) and ing or nil
end

function V._wrap(orig)
   return function(entity, transform_source, into_uri, options, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(entity, transform_source, into_uri, options, ...)
      end
      _c.calls = _c.calls + 1
      local ing = V._reused(entity, into_uri, options)
      local want = ing and radiant.entities.get_facing(entity)
      local had = ing and radiant.entities.get_facing(ing)
      if type(want) ~= 'number' or type(had) ~= 'number' or want == had then
         return orig(entity, transform_source, into_uri, options, ...)
      end
      _c.turned = _c.turned + 1
      radiant.entities.turn_to(ing, want)
      local r = { pcall(orig, entity, transform_source, into_uri, options, ...) }
      if not r[1] or r[2] == false then
         if r[1] then _c.refused = _c.refused + 1 end
         if ing:is_valid() then radiant.entities.turn_to(ing, had) end
      elseif _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1637 DELIVERED #1 an upgraded bed was checked at the old bed\'s facing (%s)', tostring(into_uri)) end)
      end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, table.maxn(r))
   end
end

function V._install(L)
   assert(type(L) == 'table', 'transform_lib missing')
   assert(rawget(L, '_aoc_v1637') == nil, 'already patched')
   local fn = rawget(L, 'transform')
   local ok, why = TIG._matches(fn, V.PIN)
   assert(ok, 'transform is not ACE\'s pinned body: ' .. tostring(why))
   L._aoc_v1637 = true
   L.transform = V._wrap(fn)
end

function V.state()
   local out = { on = V.on and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1637_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1637_fix', true) == false then
      log:always('PATCH v1637_fix SKIPPED (kill switch mods.aoc.v1637_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1637_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(MODULE)) end)
   if not ok then
      log:always('PATCH v1637_fix SKIPPED err=%s', tostring(err))
      return
   end
   V.on = true
   pcall(function() require('lib.perf_counters').register('v1637', _c) end)
   log:always('PATCH v1637_fix INSTALLED (an upgraded bed is checked at the old bed\'s facing; MP runs ACE\'s)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 13acdf72
