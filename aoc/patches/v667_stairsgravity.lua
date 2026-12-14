--[[
   V-667 (gate v667_fix, default ON since 2026-09-11 after the batch130 fix/control cells;
   kill switch mods.aoc.v667_fix=false; G-897 build/test pre-GO):
   stock data/build/prototypes/building2/stairs_widget.json:7-9 declares
   components.mod.ignore_gravity = true. "mod" is not a registered component (the sibling
   widget templates use "mob"), so the flag never reaches the widget entity's mob.

   Fix (client-local; the widget lives in the client's building editor): a wrapper on
   StairsWidget:create (stairs_widget.lua:26-29). After the original body, when the entity
   is the pinned widget uri and its JSON still carries the misplaced flag, the entity's mob
   gets set_ignore_gravity(true) -- the engine call the flag was meant to produce. Nothing
   else about the widget, its destination region or the blueprint trace changes. Install is
   skipped when the JSON no longer carries the flag under "mod" or the body drifted. One
   bounded `V667 DELIVERED #1` receipt on the first widget corrected outside a cell.
]]

local V667 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v667'))
local _installed = false
local _c = { creates = 0, corrected = 0, cell_corrected = 0, delivered = 0, err = 0 }
V667.counters = _c
V667._cell_active = false

local WIDGET = 'stonehearth:build2:entities:stairs_widget'

-- True when the entity JSON carries the misplaced flag and no real mob block.
function V667._needs_fix(json)
   local c = type(json) == 'table' and json.components
   return type(c) == 'table' and type(c.mod) == 'table' and c.mod.ignore_gravity == true and c.mob == nil
end

local function _pin(T, name, src, lo, hi)
   local fn = T[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(src, 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- The post-create step: applies the flag, counts, and reports an engine failure honestly
-- (bounded to the first rows) instead of swallowing it (G-900 stop).
local MAX_ERROR_ROWS = 3
function V667._on_create(self)
   _c.creates = _c.creates + 1
   local ok, changed = pcall(V667._apply, self._entity)
   if not ok then
      _c.err = _c.err + 1
      if _c.err <= MAX_ERROR_ROWS then
         log:always('V667 apply failed (%d/%d rows): %s', _c.err, MAX_ERROR_ROWS, tostring(changed))
      end
      return false
   end
   if changed then
      if V667._cell_active then
         _c.cell_corrected = _c.cell_corrected + 1
      else
         _c.corrected = _c.corrected + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V667 DELIVERED #1 (stairs widget mob ignore_gravity set from the misplaced mod flag)')
         end
      end
   end
   return changed
end

-- Applies the flag to one widget entity; returns true when the mob was changed.
function V667._apply(entity)
   if not entity or not entity:is_valid() or entity:get_uri() ~= WIDGET then
      return false
   end
   local mob = entity:add_component('mob')
   if not mob or mob:get_ignore_gravity() == true then
      return false
   end
   mob:set_ignore_gravity(true)
   return true
end

local function _install()
   assert(V667._needs_fix(radiant.resources.load_json(WIDGET)), 'stairs_widget.json no longer carries ignore_gravity under mod (fixed upstream or drifted)')
   local C = radiant.mods.require('stonehearth.services.client.widget.stairs_widget')
   assert(type(C) == 'table', 'StairsWidget missing')
   assert(rawget(C, '_aoc_v667') == nil, 'already patched')
   local old = _pin(C, 'create', 'stairs_widget', 26, 29)
   C._aoc_v667 = true
   C.create = function(self, ...)
      local r = old(self, ...)
      V667._on_create(self)
      return r
   end
end

function V667.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v667_fix', true) ~= true then
      log:always('PATCH v667_fix SKIPPED (kill switch mods.aoc.v667_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v667_fix %s', ok and 'INSTALLED (stairs widget ignore_gravity applied to mob at create; client-local)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v667', _c) end)
   end
end

return V667
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file add48572
