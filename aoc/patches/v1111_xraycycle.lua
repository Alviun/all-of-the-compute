--[[
   V-1111 X-ray and slice view: an entity that stands on its own child no longer sends the visibility test into
   endless recursion (kill switch v1111_fix=false; client-local).

   SubterraneanViewService:_calculate_visible (subterranean_view_service.lua:570-634; live as ACE's wrapper,
   ace_subterranean_view_service.lua:22-59, which runs the stock body unless its terrain_slice_buildings setting is
   on) decides whether an entity outside the visible volume still shows because it stands on something visible: it
   asks each solid or platform entity in the block below (:610-631) and marks those in ignore_entities so none is
   asked twice. An entity that is not a child of the terrain passes the question to its parent (:579-582) WITHOUT that
   table, so the parent starts with an empty one. When the entity below is a child of the entity being asked (a
   parent whose child's collision shape fills the block under the parent's origin), or of anything further up the
   same chain, the parent is asked again from scratch, finds the same child, and so on until Lua's call stack is
   full: the x-ray or slice toggle fails with "stack overflow" and leaves the view half updated (voluntary
   diagnostics 2026-11-13, one player's town; the error surfaced through V-696's setter, which raises it again).

   Fix: the entities being asked in the current evaluation are kept in a set. A nested ask for one that is already
   being asked answers false, as an entity in ignore_entities does (it is being decided further up). Only true cycles
   are cut: an entity reached twice on different branches is evaluated again exactly as before. The outermost call
   holds the only pcall; an error clears the set and is raised again. The owner of the class slot must be the pinned
   ACE wrapper over the stock body, or the stock body; anything else keeps the original.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1111'))
local _installed = false
local _c = { nested = 0, cycles = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

-- { source suffix, linedefined, lastlinedefined }
local PINS = {
   ace = { '/ace_subterranean_view_service.lua', 22, 59 },
   stock = { '/subterranean_view_service.lua', 570, 634 },
}

local function _where(fn)
   if type(fn) ~= 'function' then return type(fn) end
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or '?'):gsub('\\', '/') .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

local function _owner(fn)
   if type(fn) ~= 'function' then return nil end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('\\', '/')
   for name, p in pairs(PINS) do
      if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] then return name end
   end
   return nil
end
V._owner = _owner

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1111 DELIVERED #1 a visibility test that led back to an entity already being asked was cut') end)
end

-- orig(self, entity, ignore_entities, terrain_slice_buildings): the class slot's function, called as a method
function V._make(orig)
   local busy = false
   local root = nil      -- the entity the outermost call asks about
   local active = nil    -- ids being asked right now; made at the first nested ask
   local function nested(self, entity, a, b)
      _c.nested = _c.nested + 1
      local act = active
      if not act then
         act = { [root:get_id()] = true }
         active = act
      end
      local id = entity:get_id()
      if act[id] then
         _c.cycles = _c.cycles + 1
         _receipt()
         return false
      end
      act[id] = true
      local r = orig(self, entity, a, b)
      act[id] = nil
      return r
   end
   return function(self, entity, a, b)
      if busy then return nested(self, entity, a, b) end
      busy = true
      root = entity
      local ok, r = pcall(orig, self, entity, a, b)
      busy = false
      root = nil
      active = nil
      if not ok then error(r, 0) end
      return r
   end
end

-- Puts the guard on one service instance (the live one, or a cell's). Every check runs before anything is written.
function V.arm(svc)
   assert(type(svc) == 'table', 'subterranean view service missing')
   local C = getmetatable(svc)
   assert(type(C) == 'table' and rawequal(rawget(C, '__index'), C), 'service instance has no plain class metatable')
   assert(rawget(svc, '_calculate_visible') == nil, '_calculate_visible is already overridden on the instance')
   local fn = rawget(C, '_calculate_visible')
   local owner = _owner(fn)
   assert(owner, '_calculate_visible foreign: ' .. _where(fn))
   if owner == 'ace' then
      local old = rawget(C, '_ace_old__calculate_visibility')
      assert(_owner(old) == 'stock', "ACE's kept original is not the stock body: " .. _where(old))
   end
   rawset(svc, '_calculate_visible', V._make(fn))
   return owner
end

function V.disarm(svc)
   if type(svc) == 'table' then rawset(svc, '_calculate_visible', nil) end
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1111_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1111_fix', true) == false then
      log:always('PATCH v1111_fix SKIPPED (kill switch mods.aoc.v1111_fix=false)')
      return
   end
   local ok, r = pcall(function()
      local sh = rawget(_G, 'stonehearth')
      local svc = type(sh) == 'table' and rawget(sh, 'subterranean_view') or nil
      return V.arm(svc)
   end)
   log:always('PATCH v1111_fix %s', ok and ('INSTALLED (x-ray and slice view: a visibility test that leads back to an entity already being asked is cut; over '
      .. tostring(r) .. '; client-local)') or ('SKIPPED err=' .. tostring(r)))
   if ok then pcall(function() require('lib.perf_counters').register('v1111', _c) end) end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 17f6caee
